-- lib/core/enums.lua
-- Core enum constants shared across the library, gateway intents in
-- particular. Bit positions mirror Discord's Gateway Intents documentation
-- and pycord's discord.Intents.
--
-- Public Contract:
--   INTENTS: table of name -> bit value
--     Individual intent flags, e.g. INTENTS.GUILDS, INTENTS.GUILD_MESSAGES.
--
--   combine_intents(...) -> number
--     Bitwise ORs any number of intent values together.
--
--   default_intents() -> number
--     Intents with no privileged intents enabled: guilds, guild messages,
--     dm messages, reactions, typing, invites, webhooks, integrations,
--     voice states, emojis and stickers, scheduled events, polls.
--     Excludes members, presences, message_content (all privileged).
--
--   all_intents() -> number
--     Every intent bit including privileged ones.

-- luvit/LuaJIT expose a global `bit` module (bit.bor); plain Lua 5.1 does
-- not, so bor() below falls back to pure arithmetic in that case.
local has_bit_lib = rawget(_G, "bit") ~= nil
local unpack = rawget(table, "unpack") or unpack

local M = {}

M.INTENTS = {
    GUILDS = 1,
    GUILD_MEMBERS = 2,
    GUILD_MODERATION = 4,
    GUILD_EMOJIS_AND_STICKERS = 8,
    GUILD_INTEGRATIONS = 16,
    GUILD_WEBHOOKS = 32,
    GUILD_INVITES = 64,
    GUILD_VOICE_STATES = 128,
    GUILD_PRESENCES = 256,
    GUILD_MESSAGES = 512,
    GUILD_MESSAGE_REACTIONS = 1024,
    GUILD_MESSAGE_TYPING = 2048,
    DIRECT_MESSAGES = 4096,
    DIRECT_MESSAGE_REACTIONS = 8192,
    DIRECT_MESSAGE_TYPING = 16384,
    MESSAGE_CONTENT = 32768,
    GUILD_SCHEDULED_EVENTS = 65536,
    AUTO_MODERATION_CONFIGURATION = 1048576,
    AUTO_MODERATION_EXECUTION = 2097152,
    GUILD_MESSAGE_POLLS = 16777216,
    DIRECT_MESSAGE_POLLS = 33554432,
}

-- Intents that Discord requires opting in to on the developer portal.
M.PRIVILEGED_INTENTS = {
    M.INTENTS.GUILD_MEMBERS,
    M.INTENTS.GUILD_PRESENCES,
    M.INTENTS.MESSAGE_CONTENT,
}

local function bor(a, b)
    if has_bit_lib then
        return _G.bit.bor(a, b)
    end
    -- Fallback bitwise or for environments without bit32/bit (Lua 5.1 without
    -- luvit's bit library loaded). Values here fit well within 32 bits.
    local result = 0
    local bitval = 1
    while a > 0 or b > 0 do
        local abit = a % 2
        local bbit = b % 2
        if abit == 1 or bbit == 1 then
            result = result + bitval
        end
        a = (a - abit) / 2
        b = (b - bbit) / 2
        bitval = bitval * 2
    end
    return result
end

function M.combine_intents(...)
    local result = 0
    for _, value in ipairs({ ... }) do
        result = bor(result, value)
    end
    return result
end

function M.default_intents()
    local privileged = {}
    for _, value in ipairs(M.PRIVILEGED_INTENTS) do
        privileged[value] = true
    end

    local values = {}
    for _, value in pairs(M.INTENTS) do
        if not privileged[value] then
            table.insert(values, value)
        end
    end

    return M.combine_intents(unpack(values))
end

function M.all_intents()
    local values = {}
    for _, value in pairs(M.INTENTS) do
        table.insert(values, value)
    end
    return M.combine_intents(unpack(values))
end

-- Application command option types, per Discord's Application Command
-- Option Type documentation. Used when building slash command options
-- instead of writing the raw numbers inline.
M.OPTION_TYPE = {
    SUB_COMMAND = 1,
    SUB_COMMAND_GROUP = 2,
    STRING = 3,
    INTEGER = 4,
    BOOLEAN = 5,
    USER = 6,
    CHANNEL = 7,
    ROLE = 8,
    MENTIONABLE = 9,
    NUMBER = 10,
    ATTACHMENT = 11,
}

-- Discord API v10 channel and application-command context values.
M.CHANNEL_TYPE = {
    GUILD_TEXT = 0, DM = 1, GUILD_VOICE = 2, GROUP_DM = 3,
    GUILD_CATEGORY = 4, GUILD_ANNOUNCEMENT = 5,
    ANNOUNCEMENT_THREAD = 10, PUBLIC_THREAD = 11, PRIVATE_THREAD = 12,
    GUILD_STAGE_VOICE = 13, GUILD_DIRECTORY = 14, GUILD_FORUM = 15,
    GUILD_MEDIA = 16,
}
M.APPLICATION_INTEGRATION_TYPE = { GUILD_INSTALL = 0, USER_INSTALL = 1 }
M.INTERACTION_CONTEXT = { GUILD = 0, BOT_DM = 1, PRIVATE_CHANNEL = 2 }

-- Activity types, per Discord's Activity Types documentation. Used by
-- lib/models/activity.lua to tag BaseActivity subclasses and to pick
-- the right wrapper class in activity.create_activity(). Kept as a
-- plain name -> int table (same pattern as OPTION_TYPE above) rather
-- than pycord's try_enum(ActivityType, ...) machinery -- this project
-- has no generic enum-with-fallback helper, and the raw int is stored
-- as-is on every activity class's .type field, same no-wrapper
-- convention already used for e.g. ScheduledEvent.status.
M.ACTIVITY_TYPE = {
    PLAYING = 0,
    STREAMING = 1,
    LISTENING = 2,
    WATCHING = 3,
    CUSTOM = 4,
    COMPETING = 5,
}

M.COMPONENT_TYPE = {
    ACTION_ROW = 1,
    BUTTON = 2,
    STRING_SELECT = 3,
    TEXT_INPUT = 4,
    USER_SELECT = 5,
    ROLE_SELECT = 6,
    MENTIONABLE_SELECT = 7,
    CHANNEL_SELECT = 8,
    SECTION = 9,
    TEXT_DISPLAY = 10,
    THUMBNAIL = 11,
    MEDIA_GALLERY = 12,
    FILE = 13,
    SEPARATOR = 14,
    CONTAINER = 17,
    LABEL = 18,
    FILE_UPLOAD = 19,
    RADIO_GROUP = 21,
    CHECKBOX_GROUP = 22,
    CHECKBOX = 23,
    COLLAPSIBLE = 24,
    OVERFLOW_MENU = 25,
    MENU_ACTION_ITEM = 26,
    COLOR_PICKER = 28,
}

M.THUMBNAIL_SIZE = {
    LARGE_RESPONSIVE = 0,
    LARGE = 1,
    MEDIUM_RESPONSIVE = 2,
    MEDIUM = 3,
    SMALL = 4,
}

M.MENU_ACTION_ITEM_STYLE = {
    DEFAULT = 1,
    DANGER = 2,
    LINK = 3,
}

M.SEARCH_SORT_BY = {
    TIMESTAMP = "timestamp",
    RELEVANCE = "relevance",
}

M.SEARCH_SORT_ORDER = {
    ASC = "asc",
    DESC = "desc",
}

return M