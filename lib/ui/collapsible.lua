-- lib/ui/collapsible.lua
-- Collapsible layout component (Components V2, type 24).
-- Can be placed at top level or inside a Container (type 17), never nested inside another Collapsible.
--
-- Public Contract:
--   Collapsible.new(opts) -> Collapsible
--     opts.id: optional integer
--     opts.items: optional array of 1..10 item definitions
--       { label = string (1..100), description? = string (1..100), expanded? = boolean, components = { ... } }
--
--   collapsible:add_item(item) -> self
--     Appends a validated CollapsibleItem.
--
--   collapsible:to_component() -> table
--     Serializes to Discord Collapsible component payload (type 24).

local class = require("../core/class")
local validation = require("../core/validation")
local Item = require("./item")

local MAX_ITEMS = 10

local ALLOWED_CHILD_ITEM_TYPES = {
    action_row = true,
    section = true,
    text_display = true,
    media_gallery = true,
    file = true,
    separator = true,
}

local ALLOWED_CHILD_COMPONENT_TYPES = {
    [1] = true,
    [9] = true,
    [10] = true,
    [12] = true,
    [13] = true,
    [14] = true,
}

local function validate_child_component(comp, index)
    if type(comp) ~= "table" then
        error("Collapsible item component #" .. tostring(index) .. " must be a UI component", 0)
    end
    if type(comp.to_component) == "function" then
        if comp.type == "collapsible" or comp.type == "container" then
            error("Collapsible cannot contain nested Collapsible or Container components", 0)
        end
        if not ALLOWED_CHILD_ITEM_TYPES[comp.type] then
            error("Unsupported child component type in Collapsible: " .. tostring(comp.type), 0)
        end
        return comp
    end
    if type(comp.type) == "number" then
        if comp.type == 24 or comp.type == 17 then
            error("Collapsible cannot contain nested Collapsible or Container components", 0)
        end
        if not ALLOWED_CHILD_COMPONENT_TYPES[comp.type] then
            error("Unsupported raw component type in Collapsible: " .. tostring(comp.type), 0)
        end
        return comp
    end
    error("Collapsible item component #" .. tostring(index) .. " must be a UI component", 0)
end

local Collapsible = class("Collapsible", Item)

function Collapsible.new(opts)
    opts = opts or {}
    local self = setmetatable(Item.new("collapsible"), Collapsible)

    self.id = opts.id
    self.items = {}
    self.v2 = true

    if opts.items ~= nil then
        if type(opts.items) ~= "table" or #opts.items == 0 then
            error("Collapsible items must be a non-empty array of 1 to 10 items", 0)
        end
        for _, item in ipairs(opts.items) do
            self:add_item(item)
        end
    end

    return self
end

function Collapsible:add_item(item)
    if #self.items >= MAX_ITEMS then
        error("Collapsible supports at most 10 items", 0)
    end
    if type(item) ~= "table" then
        error("Collapsible item must be a table", 0)
    end
    local label_len = type(item.label) == "string" and validation.utf8_len(item.label) or 0
    if type(item.label) ~= "string" or label_len < 1 or label_len > 100 then
        error("Collapsible item label must be a string between 1 and 100 characters", 0)
    end
    if item.description ~= nil then
        local desc_len = type(item.description) == "string" and validation.utf8_len(item.description) or 0
        if type(item.description) ~= "string" or desc_len < 1 or desc_len > 100 then
            error("Collapsible item description must be a string between 1 and 100 characters", 0)
        end
    end
    if item.expanded ~= nil and type(item.expanded) ~= "boolean" then
        error("Collapsible item expanded must be a boolean", 0)
    end
    if type(item.components) ~= "table" or #item.components == 0 then
        error("Collapsible item requires at least 1 child component", 0)
    end

    local validated_components = {}
    for i, comp in ipairs(item.components) do
        validated_components[i] = validate_child_component(comp, i)
    end

    self.items[#self.items + 1] = {
        label = item.label,
        description = item.description,
        expanded = item.expanded,
        components = validated_components,
    }
    return self
end

function Collapsible:to_component()
    if #self.items < 1 or #self.items > MAX_ITEMS then
        error("Collapsible requires between 1 and 10 items", 0)
    end

    local rendered_items = {}
    for i, entry in ipairs(self.items) do
        local rendered_components = {}
        for j, comp in ipairs(entry.components) do
            rendered_components[j] = type(comp.to_component) == "function" and comp:to_component() or comp
        end
        local item_payload = {
            label = entry.label,
            components = rendered_components,
        }
        if entry.description ~= nil then
            item_payload.description = entry.description
        end
        if entry.expanded ~= nil then
            item_payload.expanded = entry.expanded
        end
        rendered_items[i] = item_payload
    end

    local component = {
        type = 24,
        items = rendered_items,
    }
    if self.id ~= nil then
        component.id = self.id
    end
    return component
end

return Collapsible
