-- lib/ui/section.lua
-- Section component (Components V2), contract mirrors pycord
-- discord.ui.Section.
--
-- Public Contract:
--   Section.new(opts) -> section
--     opts.components: array of TextDisplay items, 1 to 3
--     opts.accessory: a Thumbnail, Button, or OverflowMenu item, required
--
--   section:to_component() -> table
--     Serializes to the Discord Section component payload (type 9).

local class = require("../core/class")
local Item = require("./item")

local MAX_TEXT_DISPLAYS = 3

local Section = class("Section", Item)

local ALLOWED_ACCESSORY_TYPES = {
    thumbnail = true,
    button = true,
    overflow_menu = true,
    [11] = true,
    [2] = true,
    [25] = true,
}

function Section.new(opts)
    opts = opts or {}
    local self = setmetatable(Item.new("section"), Section)

    local components = opts.components or {}
    if #components == 0 then
        error("Section requires at least 1 component")
    end
    if #components > MAX_TEXT_DISPLAYS then
        error("Section accepts at most " .. MAX_TEXT_DISPLAYS .. " components")
    end
    if opts.accessory == nil then
        error("Section requires an accessory (Thumbnail, Button, or OverflowMenu)")
    end
    if type(opts.accessory) ~= "table" or (opts.accessory.type ~= nil and not ALLOWED_ACCESSORY_TYPES[opts.accessory.type]) then
        error("Section accessory must be a Thumbnail, Button, or OverflowMenu")
    end

    self.components = components
    self.accessory = opts.accessory
    self.id = opts.id
    self.v2 = true

    return self
end

function Section:to_component()
    local rendered = {}
    for i, component in ipairs(self.components) do
        rendered[i] = type(component.to_component) == "function" and component:to_component() or component
    end

    local payload = {
        type = 9,
        components = rendered,
        accessory = type(self.accessory.to_component) == "function" and self.accessory:to_component() or self.accessory,
    }
    if self.id ~= nil then
        payload.id = self.id
    end
    return payload
end

return Section
