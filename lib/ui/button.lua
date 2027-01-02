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

local EMPTY_OPTS = {}

local Button = class("Button", Item)

function Button.new(opts)
    opts = opts or EMPTY_OPTS

    local style = opts.style or "secondary"
    if not VALID_STYLES[style] then
        error("invalid button style: " .. tostring(style))
    end

    local label = opts.label
    if label ~= nil and (type(label) == "string" and #label or #tostring(label)) > 80 then
        error("label must be 80 characters or fewer")
    end

    local custom_id = opts.custom_id
    if custom_id ~= nil and (type(custom_id) == "string" and #custom_id or #tostring(custom_id)) > 100 then
        error("custom_id must be 100 characters or fewer")
    end

    local url = opts.url
    if custom_id ~= nil and url ~= nil then
        error("cannot mix both url and custom_id with Button")
    end

    local sku_id = opts.sku_id
    if sku_id ~= nil then
        style = "premium"
    elseif url ~= nil then
        style = "link"
    end

    if style == "link" and url == nil then
        error("url is required when style is link")
    end

    if style == "premium" and sku_id == nil then
        error("sku_id is required when style is premium")
    end

    if style ~= "link" and style ~= "premium" and custom_id == nil then
        error("custom_id is required unless style is link or premium")
    end

    local row = opts.row
    if row ~= nil and (type(row) ~= "number" or row ~= row or row % 1 ~= 0 or row < 0 or row > 4) then
        error("row must be between 0 and 4")
    end

    return setmetatable({
        type = "button",
        row = row,
        view = nil,
        style = style,
        label = label,
        custom_id = custom_id,
        url = url,
        sku_id = sku_id,
        emoji = opts.emoji,
        id = opts.id,
        disabled = opts.disabled or false,
        callback = opts.callback,
        width = 1,
    }, Button)
end

function Button:to_component()
    local style = self.style
    if style == "premium" then
        return {
            type = 2,
            style = STYLE_TO_INT[style],
            disabled = self.disabled,
            id = self.id,
            sku_id = self.sku_id,
        }
    end

    local emoji = self.emoji
    if emoji ~= nil then
        emoji = normalize_emoji(emoji)
    end

    if style == "link" then
        return {
            type = 2,
            style = STYLE_TO_INT[style],
            disabled = self.disabled,
            id = self.id,
            label = self.label,
            emoji = emoji,
            url = self.url,
        }
    end

    return {
        type = 2,
        style = STYLE_TO_INT[style],
        disabled = self.disabled,
        id = self.id,
        label = self.label,
        emoji = emoji,
        custom_id = self.custom_id,
    }
end

return Button
