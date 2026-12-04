-- spec/gateway/shard_spec.lua
-- Tests for shard connection

-- Setup package path to find lib modules
require("spec_helper")

local class = require("./core/class")
local timer_callbacks = {}

-- Mock luv for testing
local uv = {
    new_timer = function()
        local timer = {
            start = function(_, _, _, callback) timer_callbacks[#timer_callbacks + 1] = callback end,
            stop = function() end,
            close = function() end,
        }
        return timer
    end
}
package.loaded["luv"] = uv

-- Mock coro-websocket for testing
local function mock_parse_url(url)
    return { host = "gateway.discord.gg", port = 443, tls = true, pathname = url }
end
local function mock_read() return nil end
local function mock_write() end
package.loaded["coro-websocket"] = {
    connect = function()
        return {}, mock_read, mock_write
    end,
    parseUrl = mock_parse_url,
}

local Shard = require("./gateway/shard")

-- Mock HTTP client
local MockHTTPClient = class("MockHTTPClient")
function MockHTTPClient.new(token)
    local self = {
        token = token,
    }
    setmetatable(self, { __index = MockHTTPClient })
    return self
end

function MockHTTPClient:get(endpoint, callback)
    if endpoint == "/gateway/bot" then
        return {
            url = "wss://gateway.discord.gg",
            shards = 3,
            session_start_limit = {
                total = 1000,
                remaining = 999,
                reset_after = 0,
                max_concurrency = 2,
            },
        }
    end
    return { url = "wss://gateway.discord.gg" }
end

describe("Shard", function()
    before_each(function()
        -- Reset state for tests
        Shard._state = {
            connected = false,
            heartbeat_interval = nil,
            last_heartbeat = 0,
            last_ack = 0,
            missed_acks = 0,
            session_id = nil,
            seq = 0,
        }
    end)

    it("should create a new shard", function()
        local mock_client = MockHTTPClient.new("test_token")
        local shard = Shard.new(mock_client, 0, 3)
        assert.equals(0, shard.shard_id)
        assert.equals(3, shard.total_shards)
        assert.is_true(shard._state.connected == false)
    end)

    it("should have listeners table", function()
        local mock_client = MockHTTPClient.new("test_token")
        local shard = Shard.new(mock_client, 0, 3)
        assert.is_table(shard.listeners)
    end)

    it("should return self on method calls", function()
        local mock_client = MockHTTPClient.new("test_token")
        local shard = Shard.new(mock_client, 0, 3)

        assert.equals(shard, shard:reset_state())
        assert.equals(shard, shard:connect())
        assert.equals(shard, shard:identify({token = "test"}))
        assert.equals(shard, shard:resume("session1", 123))
        assert.equals(shard, shard:send_heartbeat())
        assert.equals(shard, shard:close())
    end)

    it("should have connect method", function()
        local mock_client = MockHTTPClient.new("test_token")
        local shard = Shard.new(mock_client, 0, 3)

        -- Verify the method exists and is callable
        assert.equals("function", type(shard.connect))
    end)

    it("should dispatch ready event", function()
        local mock_client = MockHTTPClient.new("test_token")
        local shard = Shard.new(mock_client, 0, 3)

        -- READY is a DISPATCH (op 0) event with t == "READY", not its own opcode
        local ready_event = { op = 0, t = "READY", s = 1, d = { session_id = "sess1" } }
        shard:dispatch(ready_event)

        -- Verify seq was updated
        assert.equals(1, shard._state.seq)
        assert.is_true(shard._state.connected)
        assert.equals("sess1", shard._state.session_id)
    end)

    it("stores the resume gateway URL and resets reconnect backoff on READY", function()
        local shard = Shard.new(MockHTTPClient.new("test_token"), 0, 3)
        shard._state.reconnect_attempt = 4
        shard:dispatch({ op = 0, t = "READY", s = 1, d = {
            session_id = "sess1", resume_gateway_url = "wss://resume.example",
        } })
        assert.equals("wss://resume.example", shard._state.resume_gateway_url)
        assert.equals(0, shard._state.reconnect_attempt)
    end)

    it("should start heartbeating after HELLO", function()
        local mock_client = MockHTTPClient.new("test_token")
        local shard = Shard.new(mock_client, 0, 3)

        local hello_event = { op = 10, d = { heartbeat_interval = 41250 } }
        shard:dispatch(hello_event)

        assert.equals(41250, shard._state.heartbeat_interval)
    end)

    it("should forward dispatch events by event name", function()
        local mock_client = MockHTTPClient.new("test_token")
        local shard = Shard.new(mock_client, 0, 3)

        local received = nil
        shard:on_event("MESSAGE_CREATE", function(d) received = d end)

        shard:dispatch({ op = 0, t = "MESSAGE_CREATE", s = 2, d = { content = "hello" } })

        assert.is_not_nil(received)
        assert.equals("hello", received.content)
    end)

    it("reports listener failures without stopping later listeners", function()
        local shard = Shard.new(MockHTTPClient.new("test_token"), 0, 3)
        local received
        shard:on_event("MESSAGE_CREATE", function() error("listener failed") end)
        shard:on_error(function(err) received = err end)
        shard:dispatch({ op = 0, t = "MESSAGE_CREATE", s = 2, d = {} })
        assert.is_not_nil(received)
        assert.is_truthy(tostring(received):find("MESSAGE_CREATE", 1, true))
    end)

    it("reports a listener failure raised after yielding", function()
        local shard = Shard.new(MockHTTPClient.new("test_token"), 0, 3)
        local listener_thread
        local received
        shard:on_event("MESSAGE_CREATE", function()
            listener_thread = coroutine.running()
            coroutine.yield()
            error("late listener failure")
        end)
        shard:on_error(function(err) received = err end)
        shard:dispatch({ op = 0, t = "MESSAGE_CREATE", s = 2, d = {} })
        assert.is_not_nil(listener_thread)
        assert.is_true(coroutine.resume(listener_thread))
        assert.is_truthy(tostring(received):find("late listener failure", 1, true))
    end)

    it("should call on_ready listeners when READY dispatches", function()
        local mock_client = MockHTTPClient.new("test_token")
        local shard = Shard.new(mock_client, 0, 3)

        local fired = false
        shard:on_ready(function() fired = true end)

        shard:dispatch({ op = 0, t = "READY", s = 1, d = {} })

        assert.is_true(fired)
    end)

    it("should track heartbeat", function()
        local mock_client = MockHTTPClient.new("test_token")
        local shard = Shard.new(mock_client, 0, 3)

        shard:send_heartbeat()

        assert.is_true(shard._state.last_heartbeat > 0)
    end)

    it("sends a JSON null heartbeat sequence before the first dispatch", function()
        local shard = Shard.new(MockHTTPClient.new("test_token"), 0, 3)
        local sent
        shard.ws = { send = function(_, payload) sent = payload end }
        shard:send_heartbeat()
        assert.is_not_nil(sent:match('"d":null'))
    end)

    it("should reset state", function()
        local mock_client = MockHTTPClient.new("test_token")
        local shard = Shard.new(mock_client, 0, 3)

        shard._state.connected = true
        shard._state.seq = 999

        shard:reset_state()

        assert.is_false(shard._state.connected)
        assert.equals(0, shard._state.seq)
    end)

    it("should reconnect when a heartbeat ACK is missing", function()
        local shard = Shard.new(MockHTTPClient.new("test_token"), 0, 3)
        shard._state.connected = true

        shard:send_heartbeat()
        assert.is_true(shard._state.awaiting_ack)
        shard:dispatch({ op = 11 })
        assert.is_false(shard._state.awaiting_ack)

        shard:send_heartbeat()
        shard:send_heartbeat()

        assert.is_false(shard._state.connected)
        assert.is_not_nil(shard._state.reconnect_timer)
    end)

    it("should reconnect after an unexpected gateway close", function()
        local shard = Shard.new(MockHTTPClient.new("test_token"), 0, 3)
        shard._state.connected = true
        shard._state.session_id = "session1"

        shard:_on_close(1006, "network lost")

        assert.is_false(shard._state.connected)
        assert.equals("session1", shard._state.session_id)
        assert.is_not_nil(shard._state.reconnect_timer)
    end)

    it("does not reconnect after a terminal gateway close code", function()
        local shard = Shard.new(MockHTTPClient.new("test_token"), 0, 3)
        local received
        shard:on_error(function(err) received = err end)
        shard:_on_close(4004, "bad token")
        assert.is_nil(shard._state.reconnect_timer)
        assert.equals(4004, received.code)
    end)

    it("retries resumable invalid sessions after its delay", function()
        local shard = Shard.new(MockHTTPClient.new("test_token"), 0, 3)
        local sent
        shard.ws = { send = function(_, payload) sent = payload end }
        shard._state.session_id = "session1"
        shard._state.seq = 12
        shard:dispatch({ op = 9, d = true })
        assert.is_not_nil(shard._state.invalid_session_timer)
        timer_callbacks[#timer_callbacks]()
        local decoded = require("./core/json_compat").decode(sent)
        assert.equals(6, decoded.op)
        assert.equals("session1", decoded.d.session_id)
        assert.equals(12, decoded.d.seq)
    end)

    it("identifies after a non-resumable invalid session", function()
        local shard = Shard.new(MockHTTPClient.new("test_token"), 0, 3)
        local sent
        shard.ws = { send = function(_, payload) sent = payload end }
        shard._state.session_id = "old-session"
        shard._state.seq = 12
        shard:dispatch({ op = 9, d = false })
        timer_callbacks[#timer_callbacks]()
        local decoded = require("./core/json_compat").decode(sent)
        assert.equals(2, decoded.op)
        assert.is_nil(shard._state.session_id)
        assert.equals(0, shard._state.seq)
    end)

    it("keeps the initial presence when reidentifying an invalid session", function()
        local client = MockHTTPClient.new("test_token")
        client._initial_status = "idle"
        client._initial_activity = { to_dict = function() return { name = "game", type = 0 } end }
        local shard = Shard.new(client, 0, 3)
        local sent
        shard.ws = { send = function(_, payload) sent = payload end }
        shard:dispatch({ op = 9, d = false })
        timer_callbacks[#timer_callbacks]()
        local decoded = require("./core/json_compat").decode(sent)
        assert.equals("idle", decoded.d.presence.status)
        assert.equals("game", decoded.d.presence.activities[1].name)
    end)

    it("maps offline initial status to invisible and clears resume_gateway_url on non-resumable invalid session", function()
        local client = MockHTTPClient.new("test_token")
        client._initial_status = "offline"
        local shard = Shard.new(client, 0, 3)
        local sent
        shard.ws = { send = function(_, payload) sent = payload end }
        shard._state.resume_gateway_url = "wss://resume.example"
        shard:dispatch({ op = 9, d = false })
        timer_callbacks[#timer_callbacks]()
        local decoded = require("./core/json_compat").decode(sent)
        assert.equals("invisible", decoded.d.presence.status)
        assert.is_nil(shard._state.resume_gateway_url)
    end)

    it("should assign self.ws on connect so send/close are not silent no-ops", function()
        -- Regression test: connect() previously only bound listeners to a local
        -- ws variable and never assigned self.ws, so Shard:send and Shard:close
        -- silently did nothing for the lifetime of the shard.
        --
        -- Uses a blocking mock_read (like the identify test below) so the
        -- ws_adapter reading coroutine does not immediately observe a closed
        -- connection and tear self.ws back down via Shard:close before this
        -- assertion runs.
        local function blocking_read() coroutine.yield() end
        local function noop_write() end
        package.loaded["coro-websocket"] = {
            connect = function() return {}, blocking_read, noop_write end,
            parseUrl = mock_parse_url,
        }
        package.loaded["gateway.shard"] = nil
        local FreshShard = require("./gateway/shard")

        local mock_client = MockHTTPClient.new("test_token")
        local shard = FreshShard.new(mock_client, 0, 3)

        shard:connect()

        assert.is_not_nil(shard.ws)

        -- restore the shared mock for any tests that run after this one
        package.loaded["coro-websocket"] = {
            connect = function() return {}, mock_read, mock_write end,
            parseUrl = mock_parse_url,
        }
        package.loaded["gateway.shard"] = nil
    end)

    it("voice_state_update serializes channel_id=nil as JSON null, not an omitted field", function()
        -- Discord's VOICE_STATE_UPDATE payload requires channel_id to be
        -- present and explicitly null to signal "leave voice channel".
        -- Lua drops table keys whose value is nil, so if the payload were
        -- built with channel_id = nil directly (instead of json.null),
        -- the field would be missing entirely from the encoded JSON,
        -- which is what caused Discord to close the whole gateway
        -- connection instead of just processing the leave.
        local sent = {}
        local function mock_read() coroutine.yield() end
        local function mock_write(message)
            if message then
                table.insert(sent, message.payload)
            end
        end
        package.loaded["coro-websocket"] = {
            connect = function() return {}, mock_read, mock_write end,
            parseUrl = mock_parse_url,
        }
        package.loaded["gateway.shard"] = nil
        local FreshShard = require("./gateway/shard")
        local json = require("./core/json_compat")

        local mock_client = MockHTTPClient.new("test_token")
        local shard = FreshShard.new(mock_client, 0, 3)
        shard:connect()
        shard:voice_state_update("guild123", nil, false, false)

        assert.equals(1, #sent)
        local decoded = json.decode(sent[1])
        assert.is_true(decoded.d.channel_id == nil or decoded.d.channel_id == json.null)
        assert.is_true(sent[1]:find('"channel_id":null', 1, true) ~= nil)

        package.loaded["coro-websocket"] = {
            connect = function() return {}, mock_read, mock_write end,
            parseUrl = mock_parse_url,
        }
        package.loaded["gateway.shard"] = nil
    end)

    it("change_presence sends opcode 3 with the activity payload wrapped in an activities list", function()
        local sent = {}
        local function mock_read() coroutine.yield() end
        local function mock_write(message)
            if message then
                table.insert(sent, message.payload)
            end
        end
        package.loaded["coro-websocket"] = {
            connect = function() return {}, mock_read, mock_write end,
            parseUrl = mock_parse_url,
        }
        package.loaded["gateway.shard"] = nil
        local FreshShard = require("./gateway/shard")
        local json = require("./core/json_compat")

        local mock_client = MockHTTPClient.new("test_token")
        local shard = FreshShard.new(mock_client, 0, 3)
        shard:connect()
        shard:change_presence("dnd", { type = 0, name = "with the API" })

        assert.equals(1, #sent)
        local decoded = json.decode(sent[1])
        assert.equals(3, decoded.op)
        assert.equals("dnd", decoded.d.status)
        assert.is_false(decoded.d.afk)
        assert.equals(1, #decoded.d.activities)
        assert.equals("with the API", decoded.d.activities[1].name)

        package.loaded["coro-websocket"] = {
            connect = function() return {}, mock_read, mock_write end,
            parseUrl = mock_parse_url,
        }
        package.loaded["gateway.shard"] = nil
    end)

    it("change_presence sends an empty activities list when clearing the activity", function()
        local sent = {}
        local function mock_read() coroutine.yield() end
        local function mock_write(message)
            if message then
                table.insert(sent, message.payload)
            end
        end
        package.loaded["coro-websocket"] = {
            connect = function() return {}, mock_read, mock_write end,
            parseUrl = mock_parse_url,
        }
        package.loaded["gateway.shard"] = nil
        local FreshShard = require("./gateway/shard")
        local json = require("./core/json_compat")

        local mock_client = MockHTTPClient.new("test_token")
        local shard = FreshShard.new(mock_client, 0, 3)
        shard:connect()
        shard:change_presence("online", nil)

        assert.equals(1, #sent)
        local decoded = json.decode(sent[1])
        assert.equals("online", decoded.d.status)
        assert.equals(0, #decoded.d.activities)

        package.loaded["coro-websocket"] = {
            connect = function() return {}, mock_read, mock_write end,
            parseUrl = mock_parse_url,
        }
        package.loaded["gateway.shard"] = nil
    end)

    it("should actually deliver identify through send after self.ws is set", function()
        local sent = {}
        -- Blocks forever, simulating a real coro-http read() that only
        -- resumes on the libuv event loop. Prevents the ws_adapter's
        -- reading coroutine from closing the socket before identify runs.
        local function mock_read() coroutine.yield() end
        local function mock_write(message)
            if message then
                table.insert(sent, message.payload)
            end
        end
        package.loaded["coro-websocket"] = {
            connect = function() return {}, mock_read, mock_write end,
            parseUrl = mock_parse_url,
        }
        package.loaded["gateway.shard"] = nil
        local FreshShard = require("./gateway/shard")

        local mock_client = MockHTTPClient.new("test_token")
        local shard = FreshShard.new(mock_client, 0, 3)
        shard:connect()
        shard:identify({ token = "test_token" })

        assert.equals(1, #sent)

        -- restore the shared mock for any tests that run after this one
        package.loaded["coro-websocket"] = {
            connect = function() return {}, mock_read, mock_write end,
            parseUrl = mock_parse_url,
        }
        package.loaded["gateway.shard"] = nil
    end)
end)
