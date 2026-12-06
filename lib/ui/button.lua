-- lib/ui/button.lua
-- Button component for discord.lua UI, contract mirrors pycord discord.ui.Button
--
-- Public Contract:
--   Button.new(opts) -> button
--     opts.style: string - one of "primary", "secondary", "success", "danger", "link". Defaults to "secondary".
--     opts.label: string or nil - up to 80 characters
--     opts.custom_id: string or nil - up to 100 characters, required unless style is "link"
--     opts.url: string or nil - required when style is "link", mutually exclusive with custom_id
--     opts.emoji: string or nil
--     opts.disabled: boolean - defaults to false
--     opts.row: number or nil - 0..4
--
--   button:to_component() -> table
--     Serializes to the Discord button component payload (type 2).

local class = require("../core/class")
local Item = require("./item")

local VALID_STYLES = {
    primary = true,
    secondary = true,
    success = true,
    danger = true,
    link = true,
    premium = true,
}

-- Discord's button component requires style as an integer
-- (https://discord.com/developers/docs/interactions/message-components#button-object-button-styles),
-- never the string name used by this library's public API.
local STYLE_TO_INT = {
    primary = 1,
    secondary = 2,
    success = 3,
    danger = 4,
    link = 5,
    premium = 6,
}

local function normalize_emoji(emoji)
    if type(emoji) == "string" then
        local animated, name, id = emoji:match("^<(a?):([^:]+):(%d+)>$")
        if id then
            return { id = id, name = name, animated = animated == "a" }
        end
        return { name = emoji }
    end
    return emoji
end

local Button = class("Button", Item)

function Button.new(opts)
    opts = opts or {}
    local self = setmetatable(Item.new("button"), Button)

    local style = opts.style or "secondary"
    if not VALID_STYLES[style] then
        error("invalid button style: " .. tostring(style))
    end

    if opts.label ~= nil and #tostring(opts.label) > 80 then
        error("label must be 80 characters or fewer")
    end

    if opts.custom_id ~= nil and #tostring(opts.custom_id) > 100 then
        error("custom_id must be 100 characters or fewer")
    end

    if opts.custom_id ~= nil and opts.url ~= nil then
        error("cannot mix both url and custom_id with Button")
    end

    if opts.sku_id ~= nil then
        style = "premium"
    elseif opts.url ~= nil then
        style = "link"
    end

    if style == "link" and opts.url == nil then
        error("url is required when style is link")
    end

    if style == "premium" and opts.sku_id == nil then
        error("sku_id is required when style is premium")
    end

    if style ~= "link" and style ~= "premium" and opts.custom_id == nil then
        error("custom_id is required unless style is link or premium")
    end

    self.style = style
    self.label = opts.label
    self.custom_id = opts.custom_id
    self.url = opts.url
    self.sku_id = opts.sku_id
    self.emoji = opts.emoji
    self.id = opts.id
    self.disabled = opts.disabled or false
    self.callback = opts.callback
    self.width = 1
    self:set_row(opts.row)

    return self
end

function Button:to_component()
    local component = {
        type = 2,
        style = STYLE_TO_INT[self.style],
        disabled = self.disabled,
    }

    if self.id ~= nil then
        component.id = self.id
    end

    if self.style == "premium" then
        component.sku_id = self.sku_id
        return component
    end

    if self.label ~= nil then
        component.label = self.label
    end

    if self.emoji ~= nil then
        component.emoji = normalize_emoji(self.emoji)
    end

    if self.style == "link" then
        component.url = self.url
    else
        component.custom_id = self.custom_id
    end

    return component
end

return Button
