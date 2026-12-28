-- lib/ui/menu_action_item.lua
-- MenuActionItem component (Components V2, type 26) used inside OverflowMenu groups.
--
-- Public Contract:
--   MenuActionItem.new(opts) -> MenuActionItem
--     opts.label: string (1..80 chars), required
--     opts.style: integer (1=DEFAULT, 2=DANGER, 3=LINK) or string ("default", "danger", "link"), default 1
--     opts.custom_id: string (1..100 chars), auto-generated for DEFAULT/DANGER, forbidden for LINK
--     opts.url: string (1..512 chars), required for LINK, forbidden for DEFAULT/DANGER
--     opts.description: string or nil (1..100 chars)
--     opts.emoji: string or partial emoji table or nil
--     opts.disabled: boolean or nil
--     opts.id: integer or nil
--     opts.callback: function or nil
--
--   item:to_component() -> table
--     Serializes to Discord MenuActionItem component payload (type 26).

local class = require("../core/class")
local enums = require("../core/enums")
local validation = require("../core/validation")
local Item = require("./item")

local STYLE_ALIASES = {
    default = enums.MENU_ACTION_ITEM_STYLE.DEFAULT,
    danger = enums.MENU_ACTION_ITEM_STYLE.DANGER,
    link = enums.MENU_ACTION_ITEM_STYLE.LINK,
}

local VALID_STYLE_INTS = {
    [1] = true,
    [2] = true,
    [3] = true,
}

local function resolve_style(style, has_url)
    if style == nil then
        return has_url and enums.MENU_ACTION_ITEM_STYLE.LINK or enums.MENU_ACTION_ITEM_STYLE.DEFAULT
    end
    if type(style) == "string" then
        local mapped = STYLE_ALIASES[style]
        if not mapped then
            error("Invalid MenuActionItem style: " .. style, 0)
        end
        return mapped
    end
    if type(style) == "number" and VALID_STYLE_INTS[style] then
        return style
    end
    error("Invalid MenuActionItem style: " .. tostring(style), 0)
end

local function normalize_emoji(emoji)
    if type(emoji) == "string" then
        local animated, name, id = emoji:match("^<(a?):([^:]+):(%d+)>$")
        if id then
            return { id = id, name = name, animated = animated == "a" }
        end
        return { name = emoji }
    end
    if type(emoji) == "table" and type(emoji.to_dict) == "function" then
        return emoji:to_dict()
    end
    return emoji
end

local MenuActionItem = class("MenuActionItem", Item)

function MenuActionItem.new(opts)
    opts = opts or {}
    local self = setmetatable(Item.new("menu_action_item"), MenuActionItem)

    local label_len = type(opts.label) == "string" and validation.utf8_len(opts.label) or 0
    if type(opts.label) ~= "string" or label_len < 1 or label_len > 80 then
        error("MenuActionItem label must be a string between 1 and 80 characters", 0)
    end
    if opts.description ~= nil then
        local desc_len = type(opts.description) == "string" and validation.utf8_len(opts.description) or 0
        if type(opts.description) ~= "string" or desc_len < 1 or desc_len > 100 then
            error("MenuActionItem description must be a string between 1 and 100 characters", 0)
        end
    end
    if opts.custom_id ~= nil and opts.url ~= nil then
        error("MenuActionItem cannot mix custom_id and url", 0)
    end
    if opts.disabled ~= nil and type(opts.disabled) ~= "boolean" then
        error("MenuActionItem disabled must be a boolean", 0)
    end

    local style = resolve_style(opts.style, opts.url ~= nil)

    if style == enums.MENU_ACTION_ITEM_STYLE.LINK then
        if opts.custom_id ~= nil then
            error("MenuActionItem with LINK style cannot have custom_id", 0)
        end
        local url_len = type(opts.url) == "string" and validation.utf8_len(opts.url) or 0
        if type(opts.url) ~= "string" or url_len < 1 or url_len > 512 then
            error("MenuActionItem with LINK style requires url (1 to 512 characters)", 0)
        end
        self.url = opts.url
        self.custom_id = nil
    else
        if opts.url ~= nil then
            error("MenuActionItem with DEFAULT or DANGER style cannot have url", 0)
        end
        if opts.custom_id ~= nil then
            if type(opts.custom_id) ~= "string" and type(opts.custom_id) ~= "number" then
                error("MenuActionItem custom_id must be a string between 1 and 100 characters", 0)
            end
            local cid = tostring(opts.custom_id)
            local cid_len = validation.utf8_len(cid)
            if cid_len < 1 or cid_len > 100 then
                error("MenuActionItem custom_id must be a string between 1 and 100 characters", 0)
            end
            self.custom_id = cid
        else
            self.custom_id = "menu_action_item_" .. tostring(math.random(1, 1e9))
        end
        self.url = nil
    end

    self.style = style
    self.label = opts.label
    self.description = opts.description
    self.emoji = opts.emoji
    self.disabled = opts.disabled
    self.id = opts.id
    self.callback = opts.callback
    self.is_v2_component = true

    return self
end

function MenuActionItem:to_component()
    local component = {
        type = 26,
        style = self.style,
        label = self.label,
    }
    if self.id ~= nil then
        component.id = self.id
    end
    if self.style == enums.MENU_ACTION_ITEM_STYLE.LINK then
        component.url = self.url
    else
        component.custom_id = self.custom_id
    end
    if self.description ~= nil then
        component.description = self.description
    end
    if self.emoji ~= nil then
        component.emoji = normalize_emoji(self.emoji)
    end
    if self.disabled ~= nil then
        component.disabled = self.disabled
    end
    return component
end

return MenuActionItem
