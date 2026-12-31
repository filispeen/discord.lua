-- lib/core/emitter.lua
-- An event emitter for discord.lua with copy-on-write listener arrays so
-- emit() never allocates a snapshot table on the hot path.
--
-- Public Contract:
--   emitter:on(event, fn) -> self
--     Subscribe to an event. Called with emitter as first argument.
--     event: string - the event name
--     fn: function - the callback function
--     Returns: self for method chaining
--
--   emitter:once(event, fn) -> self
--     Subscribe to an event once, then automatically unsubscribe.
--     event: string - the event name
--     fn: function - the callback function
--     Returns: self for method chaining
--
--   emitter:emit(event, ...) -> self
--     Emit an event, calling all subscribers in FIFO order.
--     event: string - the event name
--     ...: any - additional arguments passed to subscribers
--     Returns: self for method chaining
--
--   emitter:off(event, fn) -> self
--     Unsubscribe from an event.
--     event: string - the event name
--     fn: function or nil - specific function to remove, or nil to remove all
--     Returns: self for method chaining
--
--   emitter:getListeners(event) -> table
--     Get all subscribers for an event (useful for debugging).
--     event: string - the event name
--     Returns: table of callback functions

local M = {}

local function copy_array(src)
    local dst = {}
    for i = 1, #src do
        dst[i] = src[i]
    end
    return dst
end

-- Subscribe to an event
function M:on(event, fn)
    if type(fn) ~= "function" then
        error("Expected function as callback, got " .. type(fn))
    end

    local existing = self._listeners[event]
    if not existing then
        self._listeners[event] = { fn }
    else
        local next_list = copy_array(existing)
        next_list[#next_list + 1] = fn
        self._listeners[event] = next_list
    end
    return self
end

-- Subscribe to an event once, then unsubscribe after first call
function M:once(event, fn)
    if type(fn) ~= "function" then
        error("Expected function as callback, got " .. type(fn))
    end

    local wrapped_fn
    wrapped_fn = function(...)
        self:off(event, wrapped_fn)
        fn(...)
    end

    self:on(event, wrapped_fn)
    return self
end

-- Emit an event to all subscribers
function M:emit(event, ...)
    local callbacks = self._listeners[event]
    if not callbacks then
        return self
    end

    for i = 1, #callbacks do
        callbacks[i](self, ...)
    end

    return self
end

-- Unsubscribe from an event
function M:off(event, fn)
    local existing = self._listeners[event]
    if not existing then
        return self
    end

    if not fn then
        self._listeners[event] = nil
    else
        for i = 1, #existing do
            if existing[i] == fn then
                if #existing == 1 then
                    self._listeners[event] = nil
                else
                    local next_list = copy_array(existing)
                    table.remove(next_list, i)
                    self._listeners[event] = next_list
                end
                break
            end
        end
    end

    return self
end

-- Get all listeners for an event (for debugging)
function M.getListeners(self, event)
    return self._listeners[event] or {}
end

-- Make M callable to create an emitter
setmetatable(M, {
    __call = function()
        local instance = {
            _listeners = {}
        }
        instance.on = M.on
        instance.once = M.once
        instance.emit = M.emit
        instance.off = M.off
        instance.getListeners = M.getListeners
        return instance
    end
})

return M
