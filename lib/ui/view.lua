-- lib/ui/view.lua
-- View class, holds up to 5 rows of components and an optional timeout.
-- Contract mirrors pycord discord.ui.View (BaseView / View).
--
-- Public Contract:
--   View.new(opts) -> view
--     opts.timeout: number or nil - milliseconds before on_timeout fires. nil means no timeout.
--
--   view:add(item) -> self
--     Attaches a UI item (Button or Select). Assigns an automatic row if item.row is nil.
--     Errors if all 5 rows are full.
--
--   view:remove(item_or_custom_id) -> self
--     Detaches an item by reference or by custom_id.
--
--   view:clear() -> self
--     Removes all items.
--
--   view:timeout(ms) -> self
--     Sets or updates the timeout in milliseconds.
--
--   view:to_components() -> table
--     Serializes all items into Discord action row payloads, grouped by row.
--
--   view:stop() -> self
--     Marks the view as stopped and cancels any pending timeout.
--
--   view.on_timeout: function or nil
--     Optional callback invoked when the timeout elapses.

local class = require("../core/class")
local uv = require("../core/luv_compat")

local MAX_ROWS = 5

local View = class("View")

local function is_valid_row(row)
    return type(row) == "number" and row == row and row % 1 == 0 and row >= 0 and row < MAX_ROWS
end

local function recompute_row_weights(self)
    local weights = { 0, 0, 0, 0, 0 }
    local items = self.items
    for i = 1, #items do
        local existing = items[i]
        if not existing.v2 and existing.type ~= "action_row" and is_valid_row(existing.row) then
            local idx = existing.row + 1
            weights[idx] = weights[idx] + (existing.width or 1)
        end
    end
    self._row_weights = weights
    self._weights_dirty = false
    return weights
end

function View.new(opts)
    return setmetatable({
        items = {},
        _row_weights = { 0, 0, 0, 0, 0 },
        _weights_dirty = false,
        timeout_ms = opts and opts.timeout or nil,
        stopped = false,
        on_timeout = nil,
        _timer_handle = nil,
    }, View)
end

local function next_free_row(self, item)
    local weights = self._weights_dirty and recompute_row_weights(self) or self._row_weights
    local width = (item and item.width) or 1
    for i = 1, MAX_ROWS do
        if weights[i] + width <= 5 then
            return i - 1
        end
    end

    return nil
end

function View:add(item)
    if not item.v2 and item.type ~= "action_row" then
        if item.row ~= nil and not is_valid_row(item.row) then
            error("row must be between 0 and 4")
        end
        if item.row == nil then
            local row = next_free_row(self, item)
            if row == nil then
                error("view already has 5 full rows, cannot add more items")
            end
            item.row = row
        end
        local weights = self._weights_dirty and recompute_row_weights(self) or self._row_weights
        local idx = item.row + 1
        weights[idx] = weights[idx] + (item.width or 1)
    end

    item.view = self
    local items = self.items
    items[#items + 1] = item
    return self
end

function View:remove(item_or_custom_id)
    local target_id = item_or_custom_id
    if type(item_or_custom_id) == "table" then
        target_id = item_or_custom_id.custom_id
    end

    for i, item in ipairs(self.items) do
        if item == item_or_custom_id or item.custom_id == target_id then
            table.remove(self.items, i)
            if not item.v2 and item.type ~= "action_row" then
                self._weights_dirty = true
            end
            return self
        end
    end

    return self
end

-- Finds an attached item by custom_id, used to route an incoming
-- INTERACTION_CREATE payload to the item that should handle it.
local function find_recursive(items, custom_id)
    if custom_id == nil or type(items) ~= "table" then
        return nil
    end
    for _, item in ipairs(items) do
        if type(item) == "table" then
            if item.custom_id == custom_id then
                return item
            end
            local found = (item.accessory and find_recursive({ item.accessory }, custom_id))
                or (item.component and find_recursive({ item.component }, custom_id))
                or find_recursive(item.items, custom_id)
                or find_recursive(item.components, custom_id)
                or find_recursive(item.groups, custom_id)
            if found then
                return found
            end
        end
    end
    return nil
end

local function has_v2_recursive(items)
    if type(items) ~= "table" then
        return false
    end
    for _, item in ipairs(items) do
        if type(item) == "table" then
            if item.v2 == true or item.is_v2_component == true then
                return true
            end
            if (item.accessory and has_v2_recursive({ item.accessory }))
                or (item.component and has_v2_recursive({ item.component }))
                or has_v2_recursive(item.items)
                or has_v2_recursive(item.components)
                or has_v2_recursive(item.groups) then
                return true
            end
        end
    end
    return false
end

function View:find_item(custom_id)
    return find_recursive(self.items, custom_id)
end

function View:has_v2()
    return has_v2_recursive(self.items)
end

function View:start_timeout()
    if not self.timeout_ms or self.timeout_ms <= 0 or self.stopped then
        return self
    end
    if self._timer_handle then
        if self._timer_handle.stop then self._timer_handle:stop() end
        if self._timer_handle.close then self._timer_handle:close() end
        self._timer_handle = nil
    end
    if uv and uv.new_timer then
        local timer = uv.new_timer()
        self._timer_handle = timer
        timer:start(math.floor(self.timeout_ms), 0, function()
            if self._timer_handle ~= timer then
                return
            end
            self._timer_handle = nil
            if timer.close then timer:close() end
            if self.stopped then
                return
            end
            self.stopped = true
            if type(self.on_timeout) == "function" then
                self.on_timeout(self)
            end
        end)
    end
    return self
end

function View:clear()
    self.items = {}
    self._row_weights = { 0, 0, 0, 0, 0 }
    self._weights_dirty = false
    return self
end

function View:timeout(ms)
    self.timeout_ms = ms
    return self
end

function View:to_components()
    local rows = {}
    local components = {}
    local items = self.items

    for i = 1, #items do
        local item = items[i]
        if item.type == "action_row" or item.v2 then
            components[#components + 1] = item:to_component()
        else
            local row_idx = (item.row or 0) + 1
            local row = rows[row_idx]
            if not row then
                row = {}
                rows[row_idx] = row
            end
            row[#row + 1] = item:to_component()
        end
    end

    for i = 1, MAX_ROWS do
        local row = rows[i]
        if row then
            components[#components + 1] = { type = 1, components = row }
        end
    end

    return components
end

function View:stop()
    self.stopped = true
    if self._timer_handle then
        if self._timer_handle.stop then
            self._timer_handle:stop()
        end
        if self._timer_handle.close then
            self._timer_handle:close()
        end
        self._timer_handle = nil
    end
    return self
end

return View
