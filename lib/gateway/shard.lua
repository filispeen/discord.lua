-- lib/gateway/shard.lua
-- Single shard WebSocket connection
--
-- Public Contract:
--   Shard.new(client, shard_id, total_shards) -> Shard
--     Creates a new Shard.
--
--   Shard:connect() -> nil
--     Connects to the gateway.
--
--   Shard:identify(data) -> nil
--     Sends identify packet.
--
--   Shard:resume(session_id, seq) -> nil
--     Resumes a session.
--
--   Shard:send_heartbeat() -> nil
--     Sends a heartbeat.
--
--   Shard:change_presence(status, activity_payload, since?) -> self
--     Sends a presence update (opcode 3). activity_payload is a plain
--     dict (an Activity/Game/Streaming/CustomActivity :to_dict()
--     result), or nil to clear the activity.
--
--   Shard:on_ready(callback) -> self
--     Listen for READY event.
--
--   Shard:on_event(event, callback) -> self
--     Listen for gateway events.
--
--   Shard:dispatch(event) -> nil
--     Dispatches an event to listeners.
--
--   Shard:close() -> nil
--     Closes the connection.

local class = require("../core/class")
local errors = require("../core/errors")
local opcodes = require("./opcodes")
local json = require("../core/json_compat")
local uv = require("../core/luv_compat")
local event_dispatch = require("../core/event_dispatch")

local function require_dependency(name)
    if package.loaded["coro-channel"] then return require(name) end
    package.loaded["coro-channel"] = require("../utils")
    local ok, dependency = pcall(require, name)
    package.loaded["coro-channel"] = nil
    if not ok then error(dependency, 0) end
    return dependency
end

-- Shard class
local Shard = class("Shard")

-- Internal state
Shard._state = {
    connected = false,
    heartbeat_interval = nil,
    last_heartbeat = 0,
    last_ack = 0,
    missed_acks = 0,
    session_id = nil,
    seq = 0,
}

-- Create a new Shard
function Shard.new(client, shard_id, total_shards, gateway_url)
    local self = setmetatable({
        client = client,
        shard_id = shard_id,
        total_shards = total_shards,
        ws = nil,
        listeners = {},
        _state = {},
        _closing = false,
        _gateway_url = gateway_url,
        _on_dispatch_raw = nil,
    }, Shard)
    self:reset_state()
    return self
end

-- Reset internal state
function Shard:reset_state()
    self._state.connected = false
    self._state.heartbeat_interval = nil
    self._state.last_heartbeat = 0
    self._state.last_ack = 0
    self._state.missed_acks = 0
    self._state.awaiting_ack = false
    self._state.session_id = nil
    self._state.seq = 0
    self._state.invalid_session_timer = nil
    self._state.reconnect_attempt = 0
    self._state.resume_gateway_url = nil
    return self
end

-- Connect to the gateway
function Shard:connect()
    if self._state.connected then
        return self
    end

    self._closing = false

    local using_resume_url = self._state.session_id ~= nil and self._state.resume_gateway_url ~= nil
    local gateway_url = using_resume_url and self._state.resume_gateway_url or self._gateway_url
    if not gateway_url then
        local gateway_info = self.client:get("/gateway/bot")
        if not gateway_info or not gateway_info.url then
            error("Failed to get gateway URL")
        end
        gateway_url = gateway_info.url
        self._gateway_url = gateway_url
    end

    local websocket = require_dependency("coro-websocket")
    local utils = require("../utils")
    local ws_adapter = require("./ws_adapter")
    local function open_socket(target_url)
        target_url = target_url:gsub("/+$", "")
        local options, parse_err = utils.parseUrl(target_url .. "/?v=10&encoding=json")
        if not options then
            return nil, "Failed to parse gateway URL: " .. tostring(parse_err)
        end
        local res, read, write = websocket.connect(options)
        if not res then
            return nil, "Failed to connect to gateway: " .. tostring(read)
        end
        return res, read, write
    end

    local res, read, write = open_socket(gateway_url)
    if not res and using_resume_url then
        self._state.session_id = nil
        self._state.seq = 0
        self._state.resume_gateway_url = nil
        local fallback_url = self._gateway_url
        if not fallback_url then
            local gateway_info = self.client:get("/gateway/bot")
            fallback_url = gateway_info and gateway_info.url
            self._gateway_url = fallback_url
        end
        if fallback_url then
            res, read, write = open_socket(fallback_url)
        end
    end
    if not res then
        error(tostring(read))
    end
    local ws = ws_adapter.wrap(res, read, write)
    self.ws = ws

    -- Handle open event, real identify happens after HELLO (op 10) arrives
    ws:on("open", function()
        self._state.connected = true
    end)

    -- Handle message event
    -- core.emitter passes the emitter instance itself as the first callback
    -- argument, so the actual payload is the second argument here.
    ws:on("message", function(_, msg)
        if self.ws ~= ws then return end
        local ok, parsed = pcall(json.decode, msg)
        if not ok or type(parsed) ~= "table" then
            return
        end

        self:dispatch(parsed)
    end)

    -- Handle close event
    ws:on("close", function(_, code, reason)
        if self.ws ~= ws then return end
        self:_on_close(code, reason)
    end)

    -- Handle error event
    ws:on("error", function(_, err)
        if self.ws ~= ws then return end
        self:emit("error", errors.GatewayError.create("WebSocket error: " .. tostring(err)))
    end)

    ws:start_reading()

    return self
end

-- Send identify packet
function Shard:identify(data)
    self:send({ op = opcodes.IDENTIFY, d = data })
    return self
end

-- Send resume packet (opcode 6)
function Shard:resume(session_id, seq)
    self:send({ op = opcodes.RESUME, d = { token = self.client.token, session_id = session_id, seq = seq } })
    self._state.session_id = session_id
    self._state.seq = seq or self._state.seq
    return self
end

-- Send voice state update (opcode 4), used to join, move between, or
-- leave a voice channel. channel_id = nil disconnects from voice.
-- Discord's VOICE_STATE_UPDATE payload requires channel_id to be present
-- and explicitly null to signal "leave", not merely absent from the
-- payload. Lua tables drop keys whose value is nil, so encoding
-- channel_id = nil directly would omit the field entirely instead of
-- serializing it as JSON null, producing a malformed leave request that
-- Discord responds to by closing the whole gateway connection (not just
-- the voice one). json.null is the sentinel core.json_compat's encoder
-- recognizes and serializes as a real JSON null.
function Shard:voice_state_update(guild_id, channel_id, self_mute, self_deaf)
    self:send({
        op = opcodes.VOICE_STATE_UPDATE,
        d = {
            guild_id = guild_id,
            channel_id = channel_id or json.null,
            self_mute = self_mute or false,
            self_deaf = self_deaf or false,
        },
    })
    return self
end

-- Send a presence update (opcode 3). activity_payload should already be
-- a plain dict (the result of an Activity/Game/Streaming/CustomActivity
-- :to_dict() call), not a class instance -- callers going through
-- Client:change_presence/ShardManager:change_presence have already
-- done that conversion once so it is not repeated per shard.
-- activity_payload = nil clears the current activity. Discord expects
-- the wire value "invisible" for what pycord calls Status.offline;
-- that string mapping is done by the caller (Client:change_presence),
-- this method just forwards whatever status string it is given.
function Shard:change_presence(status, activity_payload, since)
    local activities = {}
    if activity_payload then
        activities[1] = activity_payload
    end

    if status == "idle" and not since then
        since = math.floor(os.time() * 1000)
    end

    self:send({
        op = opcodes.PRESENCE_UPDATE,
        d = {
            activities = activities,
            afk = false,
            since = since or json.null,
            status = status or "online",
        },
    })
    return self
end

-- Send heartbeat. Discord requires reconnecting when an earlier heartbeat
-- has not been acknowledged before the next one is due.
function Shard:send_heartbeat(immediate)
    if not immediate and self._state.connected and self._state.awaiting_ack then
        self:_on_close(1006, "Heartbeat ACK not received")
        return self
    end
    local sequence = self._state.seq
    if sequence == 0 then sequence = json.null end
    local heartbeat = { op = opcodes.HEARTBEAT, d = sequence }
    self:send(heartbeat)
    self._state.last_heartbeat = os.time()
    self._state.awaiting_ack = self._state.connected
    return self
end

-- Send a WebSocket message
function Shard:send(msg)
    if self.ws then
        self.ws:send(json.encode(msg))
    end
    return self
end

function Shard:_schedule_reconnect()
    if self._closing or self._state.reconnect_timer then
        return
    end

    local timer = uv.new_timer()
    self._state.reconnect_timer = timer
    local base = math.min(60000, 1000 * (2 ^ self._state.reconnect_attempt))
    self._state.reconnect_attempt = self._state.reconnect_attempt + 1
    local delay = math.floor(base * (0.8 + math.random() * 0.4))
    timer:start(delay, 0, function()
        timer:close()
        self._state.reconnect_timer = nil
        if self._closing or self._state.connected then
            return
        end

        local co = coroutine.create(function()
            local ok, err = pcall(function() self:connect() end)
            if not ok then
                self:emit("error", errors.GatewayError.create("Reconnect failed: " .. tostring(err)))
                self:_schedule_reconnect()
            end
        end)
        local ok, err = coroutine.resume(co)
        if not ok then
            self:emit("error", errors.GatewayError.create("Reconnect failed: " .. tostring(err)))
            self:_schedule_reconnect()
        end
    end)
end

function Shard:_on_close(code, reason)
    if self._state.invalid_session_timer then
        self._state.invalid_session_timer:stop()
        self._state.invalid_session_timer:close()
        self._state.invalid_session_timer = nil
    end
    if self.ws then
        local ws = self.ws
        self.ws = nil
        ws:close()
    end
    self._state.connected = false
    self._state.heartbeat_interval = nil
    self._state.missed_acks = 0
    self._state.awaiting_ack = false
    self:clear_heartbeat()
    self:emit("disconnect", { code = code or 1006, reason = reason or "Connection closed" })
    if code == 1000 or code == 1001 or code == 4003 or code == 4005 or code == 4007 or code == 4009 then
        self._state.session_id = nil
        self._state.seq = 0
        self._state.resume_gateway_url = nil
    end
    local terminal = { [4004] = true, [4010] = true, [4011] = true, [4012] = true, [4013] = true, [4014] = true }
    if terminal[code] then
        self:emit("error", errors.GatewayError.create("Gateway closed with non-recoverable code", code))
        return
    end
    self:_schedule_reconnect()
end

-- Close the connection intentionally.
function Shard:close()
    self._closing = true
    if self._state.reconnect_timer then
        self._state.reconnect_timer:stop()
        self._state.reconnect_timer:close()
        self._state.reconnect_timer = nil
    end
    if self._state.invalid_session_timer then
        self._state.invalid_session_timer:stop()
        self._state.invalid_session_timer:close()
        self._state.invalid_session_timer = nil
    end
    if self.ws then
        local ws = self.ws
        self.ws = nil
        ws:close(1000, "Normal closure")
    end
    if self._state.connected then
        self._state.connected = false
        self._state.heartbeat_interval = nil
        self._state.missed_acks = 0
        self._state.awaiting_ack = false
        self:clear_heartbeat()
        self:emit("disconnect", { code = 1000, reason = "Connection closed" })
    end
    return self
end

function Shard:_build_identify()
    local enums = require("../core/enums")
    local identify_data = {
        token = self.client.token,
        intents = self.client.intents or enums.default_intents(),
        properties = { os = "linux", browser = "discord.lua", device = "discord.lua" },
    }
    if self.total_shards and self.total_shards > 1 then
        identify_data.shard = { self.shard_id, self.total_shards }
    end
    if self.client._initial_status or self.client._initial_activity then
        local activity_payload = self.client._initial_activity and self.client._initial_activity:to_dict()
        local initial_status = self.client._initial_status or "online"
        if initial_status == "offline" then
            initial_status = "invisible"
        end
        identify_data.presence = {
            status = initial_status,
            activities = activity_payload and { activity_payload } or {},
            since = json.null,
            afk = false,
        }
    end
    return identify_data
end

-- Dispatch an incoming gateway payload to listeners.
-- Every payload has the shape { op, d, s (sequence, dispatch only), t (event name, dispatch only) }.
function Shard:dispatch(event)
    if event.s ~= nil then
        self._state.seq = event.s
    end

    if event.op == opcodes.HELLO then
        self._state.heartbeat_interval = event.d and event.d.heartbeat_interval
        self:start_heartbeat()
        if self._state.session_id then
            self:resume(self._state.session_id, self._state.seq)
        else
            self:identify(self:_build_identify())
        end
        return
    end

    if event.op == opcodes.HEARTBEAT_ACK then
        self._state.last_ack = os.time()
        self._state.missed_acks = 0
        self._state.awaiting_ack = false
        return
    end

    if event.op == opcodes.HEARTBEAT then
        self:send_heartbeat(true)
        return
    end

    if event.op == opcodes.RECONNECT then
        self:_on_close(4000, "Reconnect requested by gateway")
        return
    end

    if event.op == opcodes.INVALID_SESSION then
        if self._state.invalid_session_timer then
            self._state.invalid_session_timer:stop()
            self._state.invalid_session_timer:close()
        end
        self:emit("invalid_session", { resumable = event.d == true })
        local timer = uv.new_timer()
        self._state.invalid_session_timer = timer
        timer:start(math.random(1000, 5000), 0, function()
            if self._state.invalid_session_timer ~= timer or self._closing then
                return
            end
            self._state.invalid_session_timer = nil
            timer:close()
            if event.d == true and self._state.session_id then
                self:resume(self._state.session_id, self._state.seq)
                return
            end
            self._state.session_id = nil
            self._state.seq = 0
            self._state.resume_gateway_url = nil
            self:identify(self:_build_identify())
        end)
        return
    end

    if event.op == opcodes.DISPATCH then
        if event.t == "READY" then
            self._state.session_id = event.d and event.d.session_id
            self._state.resume_gateway_url = event.d and event.d.resume_gateway_url
            self._state.connected = true
            self._state.reconnect_attempt = 0
            self:emit("ready", event.d)
        elseif event.t == "RESUMED" then
            self._state.connected = true
            self._state.reconnect_attempt = 0
        end

        -- Synchronous internal forwarding for ShardManager before user listeners.
        if self._on_dispatch_raw then
            self._on_dispatch_raw(event)
        end
        -- Forward every dispatch event, including READY, to general listeners
        -- keyed by event name so Bot/Client can route MESSAGE_CREATE, etc.
        self:emit("event", event)
        if event.t then
            self:emit(event.t, event.d)
        end
        return
    end

    -- Unknown opcode, forward for visibility without special handling
    if self._on_dispatch_raw then
        self._on_dispatch_raw(event)
    end
    self:emit("event", event)
end

-- Start heartbeat timer using the interval received from HELLO (op 10)
function Shard:start_heartbeat()
    local interval = tonumber(self._state.heartbeat_interval)
    if not interval then
        return
    end

    -- Clear existing timer
    self:clear_heartbeat()

    local timer = uv.new_timer()
    local jitter = math.floor(interval * math.random())
    timer:start(jitter, interval, function()
        self:send_heartbeat()
    end)
    self._state.heartbeat_timer = timer
end

-- Clear heartbeat timer
function Shard:clear_heartbeat()
    if self._state.heartbeat_timer then
        self._state.heartbeat_timer:stop()
        self._state.heartbeat_timer:close()
        self._state.heartbeat_timer = nil
    end
end

local function copy_array(src)
    local dst = {}
    for i = 1, #src do
        dst[i] = src[i]
    end
    return dst
end

local function append_listener(listeners, event, callback)
    local existing = listeners[event]
    if not existing then
        listeners[event] = { callback }
    else
        local next_list = copy_array(existing)
        next_list[#next_list + 1] = callback
        listeners[event] = next_list
    end
end

-- Emit event to listeners
function Shard:emit(event, ...)
    local listeners = self.listeners[event]
    if not listeners then
        return self
    end
    local n = select("#", ...)
    local a1, a2
    local args
    if n == 1 then
        a1 = ...
    elseif n == 2 then
        a1, a2 = ...
    elseif n > 2 then
        args = { n = n, ... }
    end
    local report = function(err)
        local error_listeners = self.listeners.error
        if event ~= "error" and error_listeners and #error_listeners > 0 then
            for i = 1, #error_listeners do
                local handled, handler_err = pcall(error_listeners[i], errors.GatewayError.create("Listener failed for " .. tostring(event) .. ": " .. tostring(err)))
                if not handled and io and io.stderr then io.stderr:write(debug.traceback(tostring(handler_err), 2), "\n") end
            end
        elseif io and io.stderr then
            io.stderr:write(debug.traceback(tostring(err), 2), "\n")
        end
    end
    for i = 1, #listeners do
        local callback = listeners[i]
        if n == 0 then
            event_dispatch.run0(callback, report)
        elseif n == 1 then
            event_dispatch.run1(callback, a1, report)
        elseif n == 2 then
            event_dispatch.run2(callback, a1, a2, report)
        else
            event_dispatch.run(callback, args, report)
        end
    end
    return self
end

-- On ready event
function Shard:on_ready(callback)
    append_listener(self.listeners, "ready", callback)
    return self
end

-- On event
function Shard:on_event(event, callback)
    append_listener(self.listeners, event, callback)
    return self
end

-- On disconnect
function Shard:on_disconnect(callback)
    append_listener(self.listeners, "disconnect", callback)
    return self
end

-- On error
function Shard:on_error(callback)
    append_listener(self.listeners, "error", callback)
    return self
end

return Shard
