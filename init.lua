-- discord/lua.lua
-- Package entrypoint for discord.lua, resolved by require("./discord/lua").
--
-- Public Contract:
--   Bot(intents_or_opts, ratelimiter) -> Bot
--     Calling the module directly constructs a Bot instance, matching the
--     README/examples convention: local client = Bot()
--     The token is not passed here; it is passed to client:run(token).
--
--   discord.Bot -> Bot class
--     The underlying Bot class; pass the token only to Bot:run(token).
--
--   discord.enums -> core.enums module
--     INTENTS, combine_intents, default_intents, all_intents, OPTION_TYPE.
--     Exposed here so bots don't need a separate require("./core/enums").

local function bundle_missing()
    local ffi_ok, ffi = pcall(require, "ffi")
    if not ffi_ok or ffi.arch ~= "x64" then return false end

    local source = debug.getinfo(1, "S").source
    local root = source:match("^@(.+)[/\\][^/\\]+$")
    if not root then return false end

    local required = ffi.os == "Linux" and {
        "linux-x64/bin/ffmpeg", "linux-x64/bin/ffprobe", "linux-x64/lib/libsodium.so",
        "linux-x64/lib/libopus.so", "linux-x64/lib/libdave.so",
    } or ffi.os == "Windows" and {
        "windows-x64/bin/ffmpeg.exe", "windows-x64/bin/ffprobe.exe", "windows-x64/dll/libopus-0.x64.dll",
        "windows-x64/dll/libsodium-x64.dll", "windows-x64/dll/libdave-x64.dll", "windows-x64/dll/libssp-0.dll",
    }
    if not required then return false end

    for _, path in ipairs(required) do
        local file = io.open(root .. "/lib/bundle/" .. path, "rb")
        if not file then return true end
        file:close()
    end
    return false
end

if os.getenv("DISCORD_LUA_AUTO_INSTALL") == "1" and bundle_missing() then
    local installed, err = pcall(require, "./install")
    if not installed then io.stderr:write("discord.lua: native bundle unavailable: " .. err .. "\n") end
end

local Bot = require("./lib/commands/bot")
local Cog = require("./lib/commands/cog")
local enums = require("./lib/core/enums")

local M = {
    Bot = Bot,
    enums = enums,
    Cog = Cog,
    cog = Cog.define,
    option = require("./lib/interactions/option"),
    Embed = require("./lib/models/embed"),
    SlashGroup = require("./lib/interactions/slash_command_group"),
    checks = require("./lib/commands/checks"),
    cooldown = require("./lib/commands/cooldown"),
    tasks = require("./lib/ext/tasks"),
    pages = require("./lib/ext/pages/paginator"),
    Asset = require("./lib/models/asset"),
    Colour = require("./lib/models/colour").Colour,
    Color = require("./lib/models/colour").Color,
    PartialEmoji = require("./lib/models/partial_emoji"),
    AllowedMentions = require("./lib/models/allowed_mentions"),
    Flags = require("./lib/models/flags"),
    Permissions = require("./lib/models/permission").Permissions,
    ui = {
        View = require("./lib/ui/view"),
        ActionRow = require("./lib/ui/action_row"),
        Button = require("./lib/ui/button"),
        Select = require("./lib/ui/select"),
        Modal = require("./lib/ui/modal"),
        InputText = require("./lib/ui/input_text"),
        Checkbox = require("./lib/ui/checkbox"),
        CheckboxGroup = require("./lib/ui/checkbox_group"),
        RadioGroup = require("./lib/ui/radio_group"),
        ColorPicker = require("./lib/ui/color_picker"),
        File = require("./lib/ui/file"),
        FileUpload = require("./lib/ui/file_upload"),
        Container = require("./lib/ui/container"),
        Section = require("./lib/ui/section"),
        TextDisplay = require("./lib/ui/text_display"),
        Thumbnail = require("./lib/ui/thumbnail"),
        Separator = require("./lib/ui/separator"),
        MediaGallery = require("./lib/ui/media_gallery"),
        Label = require("./lib/ui/label"),
        Collapsible = require("./lib/ui/collapsible"),
        OverflowMenu = require("./lib/ui/overflow_menu"),
        MenuActionItem = require("./lib/ui/menu_action_item"),
    },
}

setmetatable(M, {
    __call = function(_, intents, ratelimiter)
        return Bot.new(intents, ratelimiter)
    end,
})

return M
