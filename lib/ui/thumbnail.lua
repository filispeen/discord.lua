-- lib/ui/thumbnail.lua
-- Thumbnail component (Components V2), contract mirrors pycord
-- discord.ui.Thumbnail. Used as a Section's accessory, or standalone.
--
-- Public Contract:
--   Thumbnail.new(opts) -> thumbnail
--     opts.url: string - media URL (attachment:// or https://)
--     opts.description: string or nil - alt text, up to 1024 characters
--     opts.spoiler: boolean or nil - defaults to false
--     opts.size: integer or nil - THUMBNAIL_SIZE (0..4)
--     opts.id: integer or nil - optional component id
--
--   thumbnail:to_component() -> table
--     Serializes to the Discord Thumbnail component payload (type 11).

local class = require("../core/class")
local validation = require("../core/validation")
local Item = require("./item")

local Thumbnail = class("Thumbnail", Item)

function Thumbnail.new(opts)
    opts = opts or {}
    local self = setmetatable(Item.new("thumbnail"), Thumbnail)

    if opts.url == nil then
        error("url is required for Thumbnail")
    end
    if opts.description ~= nil and validation.utf8_len(opts.description) > 1024 then
        error("description must be 1024 characters or fewer")
    end
    if opts.size ~= nil then
        if type(opts.size) ~= "number" or math.floor(opts.size) ~= opts.size
            or opts.size < 0 or opts.size > 4 then
            error("Thumbnail size must be an integer between 0 and 4", 0)
        end
    end

    self.url = opts.url
    self.description = opts.description
    self.spoiler = opts.spoiler or false
    self.size = opts.size
    self.id = opts.id

    return self
end

function Thumbnail:to_component()
    local component = {
        type = 11,
        media = { url = self.url },
        spoiler = self.spoiler,
    }

    if self.id ~= nil then
        component.id = self.id
    end
    if self.description ~= nil then
        component.description = self.description
    end
    if self.size ~= nil then
        component.size = self.size
    end

    return component
end

return Thumbnail
