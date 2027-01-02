-- lib/models/user.lua
-- User model for Discord API
--
-- Public Contract:
--   User.new(data) -> User
--     Creates a new User from API data.
--     data: table - API response data
--
--   User:id -> string
--     User's unique ID.
--
--   User:username -> string
--     User's username (can include discriminator).
--
--   User:discriminator -> string
--     User's discriminator (last 4 digits of user ID).
--
--   User:avatar -> string or nil
--     User's avatar hash (or nil if no avatar).
--
--   User:bot -> boolean
--     True if this is a bot user.
--
--   User:system -> boolean
--     True if this is a system user.

local class = require("../core/class")

-- User class
local User = class("User")

function User.new(data)
    return setmetatable({
        id = data.id,
        username = data.username,
        discriminator = data.discriminator,
        avatar = data.avatar,
        avatar_asset = data.avatar and require("./asset").from_avatar(data.id, data.avatar) or nil,
        bot = data.bot or false,
        system = data.system or false,
        mfa_enabled = data.mfa_enabled or false,
        locale = data.locale or "en-US",
        verified = data.verified or false,
        email = data.email or nil,
        flags = data.flags or 0,
        premium_type = data.premium_type or 0,
        global_name = data.global_name,
        accent_color = data.accent_color,
        banner = data.banner,
        banner_asset = data.banner and require("./asset").from_icon(data.id, data.banner, "banners") or nil,
        primary_guild = data.primary_guild and require("./primary_guild").new(data.primary_guild) or nil,
        collectibles = data.collectibles and require("./collectibles").Collectibles.new(data.collectibles) or nil,
    }, User)
end

-- Get display username (with discriminator if applicable)
function User:get_display_name()
    if self.bot then
        return self.username
    end
    return self.username .. "#" .. self.discriminator
end

return User
