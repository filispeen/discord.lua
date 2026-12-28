-- lib/ui/container.lua
-- Container component (Components V2), contract mirrors pycord
-- discord.ui.Container.
--
-- Public Contract:
--   Container.new(opts) -> container
--     opts.components: array of items with :to_component() (TextDisplay,
--     Section, MediaGallery, Separator, Collapsible, or ActionRow), required.
--     opts.accent_color: number or nil - a color int shown as a left border
--     opts.spoiler: boolean or nil - defaults to false
--
--   container:add_item(item) -> self
--     Appends one more child component item.
--
--   container:to_component() -> table
--     Serializes to the Discord Container component payload (type 17).

local class = require("../core/class")
local Item = require("./item")

local Container = class("Container", Item)

local function validate_container_child(item)
    if type(item) == "table" and (item.type == "container" or item.type == 17) then
        error("Container cannot contain a nested Container", 0)
    end
    return item
end

function Container.new(opts)
    opts = opts or {}
    local self = setmetatable(Item.new("container"), Container)

    self.components = {}
    for i, comp in ipairs(opts.components or {}) do
        self.components[i] = validate_container_child(comp)
    end
    self.accent_color = opts.accent_color
    self.spoiler = opts.spoiler or false
    self.id = opts.id
    self.v2 = true

    return self
end

function Container:add_item(item)
    table.insert(self.components, validate_container_child(item))
    return self
end

function Container:to_component()
    local rendered = {}
    for i, component in ipairs(self.components) do
        rendered[i] = type(component.to_component) == "function" and component:to_component() or component
    end

    local component = {
        type = 17,
        components = rendered,
        spoiler = self.spoiler,
    }

    if self.id ~= nil then
        component.id = self.id
    end
    if self.accent_color ~= nil then
        component.accent_color = self.accent_color
    end

    return component
end

return Container
