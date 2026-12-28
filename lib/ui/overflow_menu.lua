-- lib/ui/overflow_menu.lua
-- OverflowMenu component (Components V2, type 25).
-- Must be placed inside an ActionRow (width 1) or as a Section accessory, never top-level.
--
-- Public Contract:
--   OverflowMenu.new(opts) -> OverflowMenu
--     opts.id: optional integer
--     opts.groups: optional array of 1..8 groups (each { label? = string (1..80), components = { MenuActionItem... } })
--     opts.row: optional row index 0..4 when added directly to a View
--
--   overflow:add_group(group_or_components, label) -> self
--     Appends a group of MenuActionItem components (max 8 groups, max 8 total items across all groups).
--
--   overflow:to_component() -> table
--     Serializes to Discord OverflowMenu component payload (type 25).

local class = require("../core/class")
local validation = require("../core/validation")
local Item = require("./item")

local MAX_GROUPS = 8
local MAX_TOTAL_ITEMS = 8

local OverflowMenu = class("OverflowMenu", Item)

local function count_total_items(groups)
    local total = 0
    for _, group in ipairs(groups) do
        total = total + #group.components
    end
    return total
end

local function is_menu_action_item(comp)
    if type(comp) ~= "table" then
        return false
    end
    if comp.type == "menu_action_item" and type(comp.to_component) == "function" then
        return true
    end
    if comp.type == 26 then
        return true
    end
    return false
end

function OverflowMenu.new(opts)
    opts = opts or {}
    local self = setmetatable(Item.new("overflow_menu"), OverflowMenu)

    self.id = opts.id
    self.groups = {}
    self.width = 1
    self.is_v2_component = true
    self:set_row(opts.row)

    if opts.groups ~= nil then
        if type(opts.groups) ~= "table" or #opts.groups == 0 then
            error("OverflowMenu groups must be a non-empty array of 1 to 8 groups", 0)
        end
        for _, group in ipairs(opts.groups) do
            self:add_group(group)
        end
    end

    return self
end

function OverflowMenu:add_group(group_or_components, label)
    if #self.groups >= MAX_GROUPS then
        error("OverflowMenu supports at most 8 groups", 0)
    end
    if type(group_or_components) ~= "table" then
        error("OverflowMenu group must be a table", 0)
    end

    local group_label = label
    local components
    if group_or_components.components ~= nil then
        components = group_or_components.components
        if group_label == nil then
            group_label = group_or_components.label
        end
    else
        components = group_or_components
    end

    if group_label ~= nil then
        local label_len = type(group_label) == "string" and validation.utf8_len(group_label) or 0
        if type(group_label) ~= "string" or label_len < 1 or label_len > 80 then
            error("OverflowMenu group label must be a string between 1 and 80 characters", 0)
        end
    end

    if type(components) ~= "table" or #components < 1 or #components > MAX_TOTAL_ITEMS then
        error("OverflowMenu group requires between 1 and 8 MenuActionItem components", 0)
    end

    local current_total = count_total_items(self.groups)
    if current_total + #components > MAX_TOTAL_ITEMS then
        error("OverflowMenu supports at most 8 MenuActionItem components across all groups", 0)
    end

    local validated = {}
    for i, comp in ipairs(components) do
        if not is_menu_action_item(comp) then
            error("OverflowMenu group component #" .. tostring(i) .. " must be a MenuActionItem", 0)
        end
        validated[i] = comp
    end

    self.groups[#self.groups + 1] = {
        label = group_label,
        components = validated,
    }
    return self
end

function OverflowMenu:to_component()
    if #self.groups < 1 or #self.groups > MAX_GROUPS then
        error("OverflowMenu requires between 1 and 8 groups", 0)
    end

    local total = count_total_items(self.groups)
    if total < 1 or total > MAX_TOTAL_ITEMS then
        error("OverflowMenu requires between 1 and 8 MenuActionItem components in total", 0)
    end

    local rendered_groups = {}
    for i, group in ipairs(self.groups) do
        local rendered_components = {}
        for j, comp in ipairs(group.components) do
            rendered_components[j] = type(comp.to_component) == "function" and comp:to_component() or comp
        end
        local group_payload = {
            components = rendered_components,
        }
        if group.label ~= nil then
            group_payload.label = group.label
        end
        rendered_groups[i] = group_payload
    end

    local component = {
        type = 25,
        groups = rendered_groups,
    }
    if self.id ~= nil then
        component.id = self.id
    end
    return component
end

return OverflowMenu
