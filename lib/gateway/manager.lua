-- lib/gateway/manager.lua
-- Shard manager for multiple WebSocket connections
--
-- Public Contract:
--   ShardManager.new(client, max_concurrency) -> ShardManager
--     Creates a new ShardManager.
--
--   ShardManager:start() -> nil
--     Starts all shards with max_concurrency limit.
--
--   ShardManager:stop() -> nil
--     Stops all shards.
--
--   ShardManager:get_shard(id) -> Shard or nil
--     Gets a shard by ID.
--
--   ShardManager:shards() -> table
--     Gets all shards.
--
--   ShardManager:dispatch(event) -> nil
--     Dispatches an event to all shards.
--
--   ShardManager:change_presence(status, activity, shard_id?) -> boolean, string?
--     Sends a presence update (opcode 3) through one shard or every
--     shard when shard_id is nil.
--
--   ShardManager:on_ready(callback) -> self
--     Listen for bot ready event.
--
--   ShardManager:on_shard_ready(shard_id, callback) -> self
--     Listen for individual shard ready event.
--
--   ShardManager:on_shard_error(shard_id, callback) -> self
--     Listen for individual shard error event.
--
--   ShardManager:on_shard_disconnect(shard_id, callback) -> self
--     Listen for individual shard disconnect event.
--
--   ShardManager:wait_for_shard(shard_id, timeout) -> boolean
--     Wait for a shard to be ready (deprecated, use on_shard_ready).

local class = require("../core/class")
local Shard = require("./shard")
local uv = require("../core/luv_compat")
local event_dispatch = require("../core/event_dispatch")

-- ShardManager class
local ShardManager = class("ShardManager")

local function remove_timer(state, timer)
    for index, current in ipairs(state.timers or {}) do
        if current == timer then
            table.remove(state.timers, index)
            return
        end
    end
end

local function close_timer(state, timer)
    remove_timer(state, timer)
    if not timer then return end
    if uv.is_closing and uv.is_closing(timer) then return end
    timer:stop()
    timer:close()
end

-- Internal state
ShardManager._state = {
    shards = {},
    max_concurrency = 1,
    ready_event = nil,
}

-- Create a new ShardManager
function ShardManager.new(client, max_concurrency)
    return setmetatable({
        client = client,
        max_concurrency = max_concurrency or 1,
        _explicit_max_concurrency = max_concurrency ~= nil,
        _shards = {},
        listeners = {},
        _sync_dispatch = {},
    }, ShardManager)
end

-- Start all shards with auto-sharding support
function ShardManager:start()
    -- Get shard configuration from gateway. Discord returns
    -- { url, shards, session_start_limit = { max_concurrency, ... } },
    -- not wrapped in a "data" key.
    local gateway_info = self.client:get("/gateway/bot")
    if not gateway_info then
        return self
    end

    -- Parse shard count and max concurrency
    local shards = gateway_info.shards or 1
    local max_concurrency = 1
    if gateway_info.session_start_limit then
        max_concurrency = gateway_info.session_start_limit.max_concurrency or 1
    end

    -- Update max concurrency
    if self._explicit_max_concurrency then
        self.max_concurrency = math.min(self.max_concurrency, max_concurrency)
    else
        self.max_concurrency = max_concurrency
    end

    -- Create shards
    for i = 1, shards do
        local shard_id = i - 1
        local shard = Shard.new(self.client, shard_id, shards, gateway_info.url)
        shard._on_dispatch_raw = function(payload)
            self:_forward_dispatch(payload)
        end
        shard:on_error(function(err)
            for _, entry in ipairs(self.listeners.shard_error or {}) do
                if entry.shard_id == nil or entry.shard_id == shard_id then
                    entry.callback(shard_id, shard, err)
                end
            end
        end)
        shard:on_disconnect(function(payload)
            for _, entry in ipairs(self.listeners.shard_disconnect or {}) do
                if entry.shard_id == nil or entry.shard_id == shard_id then
                    entry.callback(shard_id, shard, payload)
                end
            end
        end)
        self._shards[shard_id] = shard
    end

    self._state = { timers = {}, queues = {}, ready_count = 0, all_ready_fired = false }
    for bucket = 0, self.max_concurrency - 1 do
        self._state.queues[bucket] = {}
    end
    for shard_id = 0, shards - 1 do
        table.insert(self._state.queues[shard_id % self.max_concurrency], shard_id)
    end

    local function fire_ready_listeners_once_all_up(ready_payload)
        if not self._state.all_ready_fired and self._state.ready_count >= shards then
            self._state.all_ready_fired = true
            if self.listeners.ready then
                for _, callback in ipairs(self.listeners.ready) do
                    callback(ready_payload)
                end
            end
        end
    end

    local start_bucket
    start_bucket = function(bucket)
        local queue = self._state.queues[bucket]
        local shard_id = table.remove(queue, 1)
        if shard_id == nil then return end
        local shard = self._shards[shard_id]
        local completed = false
        local timeout
        local function schedule_next()
            local delay = uv.new_timer()
            table.insert(self._state.timers, delay)
            delay:start(5000, 0, function()
                close_timer(self._state, delay)
                start_bucket(bucket)
            end)
        end
        local function launch_next()
            if completed then return end
            completed = true
            close_timer(self._state, timeout)
            self._state.ready_count = self._state.ready_count + 1
            schedule_next()
        end
        local function failed(err)
            if completed then return end
            completed = true
            close_timer(self._state, timeout)
            shard:emit("error", err)
            schedule_next()
        end
        shard:on_ready(function(ready_payload)
            if self.listeners["shard_ready"] then
                for _, entry in ipairs(self.listeners["shard_ready"]) do
                    if entry.shard_id == nil or entry.shard_id == shard_id then
                        entry.callback(shard_id, shard, ready_payload)
                    end
                end
            end
            launch_next()
            fire_ready_listeners_once_all_up(ready_payload)
        end)
        local function on_timeout()
            if completed then return end
            completed = true
            close_timer(self._state, timeout)
            schedule_next()
        end
        timeout = uv.new_timer()
        table.insert(self._state.timers, timeout)
        timeout:start(30000, 0, on_timeout)
        coroutine.wrap(function()
            local ok, err = pcall(function() shard:connect() end)
            if not ok then failed(err) end
        end)()
    end

    for bucket = 0, self.max_concurrency - 1 do
        start_bucket(bucket)
    end

    return self
end

-- Stop all shards
function ShardManager:stop()
    local timers = self._state and self._state.timers or {}
    while #timers > 0 do
        local timer = timers[#timers]
        local ok = pcall(close_timer, self._state, timer)
        if not ok then table.remove(timers, #timers) end
    end
    for _, shard in pairs(self._shards) do
        shard:close()
    end
    self._shards = {}
    return self
end

-- Get a shard by ID
function ShardManager:get_shard(id)
    return self._shards[id]
end

-- Computes which shard a guild belongs to, per Discord's sharding formula:
-- shard_id = (guild_id >> 22) % num_shards. guild_id is a snowflake, often
-- passed as a string since it can exceed the safe integer range as text;
-- the shift is done via division since Lua's numbers are doubles and
-- native bitwise ops are not safe/available across all Lua 5.1/LuaJIT
-- setups for numbers this large.
function ShardManager:guild_shard_id(guild_id)
    local num_shards = 0
    for _ in pairs(self._shards) do
        num_shards = num_shards + 1
    end
    if num_shards == 0 then
        return 0
    end

    local s = tostring(guild_id or "0"):match("^(%d+)") or "0"
    local quotient_digits = {}
    local rem = 0
    local divisor = 4194304
    for i = 1, #s do
        local acc = rem * 10 + tonumber(s:sub(i, i))
        local q = math.floor(acc / divisor)
        rem = acc % divisor
        if #quotient_digits > 0 or q > 0 then
            quotient_digits[#quotient_digits + 1] = tostring(q)
        end
    end
    local mod = 0
    for i = 1, #quotient_digits do
        mod = (mod * 10 + tonumber(quotient_digits[i])) % num_shards
    end
    return mod
end

-- Gets the shard responsible for a given guild.
function ShardManager:get_shard_for_guild(guild_id)
    return self:get_shard(self:guild_shard_id(guild_id))
end

-- Get all shards
function ShardManager:shards()
    return self._shards
end

-- Dispatch event to all shards
function ShardManager:dispatch(event)
    for _, shard in pairs(self._shards) do
        shard:emit(event)
    end
    return self
end

-- Sends a voice state update (opcode 4) through the shard responsible
-- for the given guild. channel_id = nil disconnects from voice.
function ShardManager:voice_state_update(guild_id, channel_id, self_mute, self_deaf)
    local shard = self:get_shard_for_guild(guild_id)
    if not shard then
        return false, "no shard available for guild " .. tostring(guild_id)
    end
    shard:voice_state_update(guild_id, channel_id, self_mute, self_deaf)
    return true
end

-- Sends a presence update (opcode 3) to one shard (shard_id) or, when
-- shard_id is nil, to every shard the manager knows about -- mirrors
-- pycord's AutoShardedClient.change_presence, which updates every
-- shard's own gateway connection since presence is per-connection, not
-- something a single gateway message can broadcast for the whole bot.
-- activity is a BaseActivity-like instance (Game/Streaming/Activity/
-- CustomActivity, see lib/models/activity.lua) with a :to_dict()
-- method, or nil to clear it; :to_dict() is called once up front
-- rather than once per shard.
function ShardManager:change_presence(status, activity, shard_id)
    local activity_payload = nil
    if activity ~= nil then
        if type(activity.to_dict) ~= "function" then
            error("activity must be a BaseActivity (Game/Streaming/Activity/CustomActivity) with a to_dict method", 0)
        end
        activity_payload = activity:to_dict()
    end

    if shard_id ~= nil then
        local shard = self:get_shard(shard_id)
        if not shard then
            return false, "no shard available with id " .. tostring(shard_id)
        end
        shard:change_presence(status, activity_payload)
        return true
    end

    for _, shard in pairs(self._shards) do
        shard:change_presence(status, activity_payload)
    end
    return true
end

local function copy_array(src)
    local dst = {}
    for i = 1, #src do
        dst[i] = src[i]
    end
    return dst
end

-- Internal: subscribe a synchronous dispatch handler (used by Client built-in
-- cache/model handlers so we don't spawn redundant internal coroutines).
function ShardManager:_on_dispatch_sync(name, callback)
    if not self._sync_dispatch then
        self._sync_dispatch = {}
    end
    local existing = self._sync_dispatch[name]
    if not existing then
        self._sync_dispatch[name] = { callback }
    else
        local next_list = copy_array(existing)
        next_list[#next_list + 1] = callback
        self._sync_dispatch[name] = next_list
    end
    return self
end

-- Subscribe to a named gateway dispatch event (e.g. "MESSAGE_CREATE").
-- Fires with the event's d payload, mirroring Shard:emit(event.t, event.d).
function ShardManager:on_dispatch(name, callback)
    if not self.listeners.dispatch then
        self.listeners.dispatch = {}
    end
    local existing = self.listeners.dispatch[name]
    if not existing then
        self.listeners.dispatch[name] = { callback }
    else
        local next_list = copy_array(existing)
        next_list[#next_list + 1] = callback
        self.listeners.dispatch[name] = next_list
    end
    return self
end

local function report_dispatch_error(self, event_name, err)
    local handlers = self.listeners.error or self.listeners.event_error
    if handlers and #handlers > 0 then
        for i = 1, #handlers do
            local handled, handler_err = pcall(handlers[i], event_name, err)
            if not handled and io and io.stderr then io.stderr:write(debug.traceback(tostring(handler_err), 2), "\n") end
        end
    elseif io and io.stderr then
        io.stderr:write(debug.traceback(tostring(err), 2), "\n")
    end
end

-- Internal: routes a raw gateway payload (op/d/s/t) from any shard to
-- internal sync handlers and listeners registered via on_dispatch.
function ShardManager:_forward_dispatch(payload)
    if not payload or not payload.t then
        return
    end
    local event_name = payload.t
    local data = payload.d
    local sync_subs = self._sync_dispatch and self._sync_dispatch[event_name]
    if sync_subs then
        for i = 1, #sync_subs do
            local ok, err = pcall(sync_subs[i], data)
            if not ok then
                report_dispatch_error(self, event_name, err)
            end
        end
    end
    local subs = self.listeners.dispatch and self.listeners.dispatch[event_name]
    if not subs then
        return
    end
    local report = function(err)
        report_dispatch_error(self, event_name, err)
    end
    for i = 1, #subs do
        event_dispatch.run1(subs[i], data, report)
    end
end

-- On ready event
function ShardManager:on_ready(callback)
    if not self.listeners.ready then
        self.listeners.ready = {}
    end
    table.insert(self.listeners.ready, callback)
    return self
end

-- On shard ready
function ShardManager:on_shard_ready(shard_id, callback)
    if not self.listeners["shard_ready"] then
        self.listeners["shard_ready"] = {}
    end
    table.insert(self.listeners["shard_ready"], { shard_id = shard_id, callback = callback })
    return self
end

-- On shard error
function ShardManager:on_shard_error(shard_id, callback)
    if not self.listeners["shard_error"] then
        self.listeners["shard_error"] = {}
    end
    table.insert(self.listeners["shard_error"], { shard_id = shard_id, callback = callback })
    return self
end

-- On shard disconnect
function ShardManager:on_shard_disconnect(shard_id, callback)
    if not self.listeners["shard_disconnect"] then
        self.listeners["shard_disconnect"] = {}
    end
    table.insert(self.listeners["shard_disconnect"], { shard_id = shard_id, callback = callback })
    return self
end

-- Helper to wait for shard to be ready
function ShardManager:wait_for_shard(shard_id, timeout)
    timeout = timeout or 10000
    local shard = self._shards[shard_id]
    if shard and shard._state.connected then return true end
    local thread = coroutine.running()
    if not thread then return false end
    local deadline = uv.now() + timeout
    local timer = uv.new_timer()
    timer:start(0, 100, function()
        local current = self._shards[shard_id]
        if current and current._state.connected then
            timer:stop()
            timer:close()
            if coroutine.status(thread) == "suspended" then coroutine.resume(thread, true) end
        elseif uv.now() >= deadline then
            timer:stop()
            timer:close()
            if coroutine.status(thread) == "suspended" then coroutine.resume(thread, false) end
        end
    end)
    return coroutine.yield()
end

return ShardManager
