-- lib/models/embed.lua
-- Embed model for Discord API

local class = require("../core/class")
local Colour = require("./colour").Colour
local json_compat = require("../core/json_compat")

local EMPTY_DATA = {}

-- Embed class
local Embed = class("Embed")

function Embed.new(data)
    data = data or EMPTY_DATA
    local color = data.color or 0
    return setmetatable({
        title = data.title,
        type = data.type or "rich",
        url = data.url,
        description = data.description,
        color = color,
        colour = Colour.new(color),
        timestamp = data.timestamp,
        footer = data.footer,
        image = data.image,
        thumbnail = data.thumbnail,
        author = data.author,
        fields = data.fields or {},
        provider = data.provider,
        video = data.video,
        attachments = data.attachments,
        mentions = data.mentions,
        mention_roles = data.mention_roles,
        mention_channels = data.mention_channels,
        pinned = data.pinned or false,
        webhook_id = data.webhook_id,
    }, Embed)
end

local function colour_value(value)
    return type(value) == "table" and value.value or value
end

function Embed.with_author(self, name, url, icon_url, color)
    self.author = {name = name, url = url, icon_url = icon_url}
    if color then self:with_color(color) end
    return self
end

function Embed.with_thumbnail(self, url, color)
    self.thumbnail = { url = url }
    if color then self:with_color(color) end
    return self
end

function Embed.with_image(self, url, color)
    self.image = { url = url }
    if color then self:with_color(color) end
    return self
end

function Embed.with_video(self, url, color)
    self.video = {url = url}
    if color then self:with_color(color) end
    return self
end

function Embed.with_provider(self, name, url, image_url, color)
    self.provider = {name = name, url = url, image_url = image_url}
    if color then self:with_color(color) end
    return self
end

function Embed.with_footer(self, text, icon_url, color)
    self.footer = {text = text, icon_url = icon_url}
    if color then self:with_color(color) end
    return self
end

function Embed.with_timestamp(self)
    self.timestamp = os.date("!%Y-%m-%dT%H:%M:%SZ")
    return self
end

function Embed.with_field(self, name, value, inline)
    local fields = self.fields
    fields[#fields + 1] = { name = name, value = value, inline = inline or false }
    return self
end

function Embed.with_fields(self, fields)
    for _, field in ipairs(fields) do
        self:with_field(field.name, field.value, field.inline)
    end
    return self
end

function Embed.with_color(self, color)
    self.color = colour_value(color)
    self.colour = Colour.new(self.color)
    return self
end

function Embed.set_title(self, title, url, color)
    self.title = title
    self.url = url
    if color then self:with_color(color) end
    return self
end

function Embed.set_description(self, desc, color)
    self.description = desc
    if color then self:with_color(color) end
    return self
end

function Embed.to_dict(self)
    local out = {
        title = self.title,
        type = self.type,
        url = self.url,
        description = self.description,
        color = self.color,
        timestamp = self.timestamp,
        footer = self.footer,
        image = self.image,
        thumbnail = self.thumbnail,
        author = self.author,
        provider = self.provider,
        video = self.video,
    }
    if self.fields and #self.fields > 0 then
        out.fields = self.fields
    end
    return out
end

function Embed.to_json(self)
    return json_compat.encode(self:to_dict())
end

-- Create a new embed (factory function)
function Embed.create()
    return Embed.new()
end

return Embed
