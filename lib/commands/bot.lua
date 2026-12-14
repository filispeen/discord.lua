-- lib/commands/bot.lua
-- Bot class for ext.commands

local class = require("../core/class")
local Embed = require("../models/embed")
local CommandTree = require("../interactions/command_tree")
local uv = require("../core/luv_compat")
local event_dispatch = require("../core/event_dispatch")
local enums = require("../core/enums")
local unpack = rawget(table, "unpack") or unpack

local Bot = class('Bot')

local function apply_command_options(command, options)
    for _, field in ipairs({
        "name_localizations", "description_localizations", "default_member_permissions",
        "integration_types", "contexts", "nsfw", "handler",
    }) do
        if options[field] ~= nil then command[field] = options[field] end
    end
end

-- Per-instance __index: falls through to Bot's methods for everything,
-- except "user", which reads live from self.client.user (set once the
-- READY payload arrives) so bot.user works the same way pycord's
-- Bot.user does, without needing to copy/sync the value on every ready.
local function resolve_intents_option(value)
    if value == nil or type(value) == "number" then
        return value
    end
    if type(value) == "table" then
        local bits = {}
        for _, entry in ipairs(value) do
            if type(entry) == "number" then
                table.insert(bits, entry)
            elseif type(entry) == "string" then
                local flag = enums.INTENTS[entry:upper()]
                if not flag then
                    error("Unknown intent: " .. tostring(entry), 0)
                end
                table.insert(bits, flag)
            else
                error("Invalid intent entry: " .. tostring(entry), 0)
            end
        end
        if #bits == 0 then
            return 0
        end
        return enums.combine_intents(unpack(bits))
    end
    error("Bot.new(opts) expects opts.intents to be a number or array of intent names", 0)
end

local function compile_wildcard_pattern(pattern)
    local parts = {}
    local pos = 1
    while true do
        local star = pattern:find("*", pos, true)
        if not star then
            local literal = pattern:sub(pos):gsub("([%(%)%.%%%+%-%?%[%]%^%$])", "%%%1")
            table.insert(parts, literal)
            break
        end
        local literal = pattern:sub(pos, star - 1):gsub("([%(%)%.%%%+%-%?%[%]%^%$])", "%%%1")
        table.insert(parts, literal)
        table.insert(parts, "(.-)")
        pos = star + 1
    end
    return "^" .. table.concat(parts) .. "$"
end

local function match_pattern_entry(entries, custom_id, is_active)
    for _, entry in ipairs(entries or {}) do
        if not is_active or is_active(entry) then
            local captures = { string.match(custom_id, entry.lua_pattern) }
            if #captures > 0 then
                return entry, captures
            end
        end
    end
    return nil, nil
end

local function remove_pattern_entry(entries, pattern)
    for i = #entries, 1, -1 do
        if entries[i].pattern == pattern then
            table.remove(entries, i)
        end
    end
end

local function upsert_pattern_entry(entries, pattern, fields)
    local entry = {
        pattern = pattern,
        lua_pattern = compile_wildcard_pattern(pattern),
    }
    for k, v in pairs(fields) do
        entry[k] = v
    end
    for i, existing in ipairs(entries) do
        if existing.pattern == pattern then
            entries[i] = entry
            return entry
        end
    end
    table.insert(entries, entry)
    return entry
end

local function bot_index(instance, key)
    if key == "user" then
        local client = rawget(instance, "client")
        return client and client.user or nil
    end
    if key == "rest" then
        local client = rawget(instance, "client")
        return client and client.rest or nil
    end
    if key == "application_id" then
        local client = rawget(instance, "client")
        return client and client.application_id or nil
    end
    return Bot[key]
end

function Bot.new(intents, ratelimiter)
    local opts = nil
    if type(intents) == "table" then
        opts = intents
        if ratelimiter ~= nil and type(ratelimiter) ~= "table" then
            error("Bot.new(intents, ratelimiter) expects a ratelimiter table", 0)
        end
        if opts.ratelimiter ~= nil and type(opts.ratelimiter) ~= "table" then
            error("Bot.new(opts) expects opts.ratelimiter to be a table", 0)
        end
        intents = resolve_intents_option(opts.intents)
        ratelimiter = opts.ratelimiter or ratelimiter
    else
        if intents ~= nil and type(intents) ~= "number" then
            error("Bot.new(intents, ratelimiter) expects a numeric intents bitfield; pass the token to run(token)", 0)
        end
        if ratelimiter ~= nil and type(ratelimiter) ~= "table" then
            error("Bot.new(intents, ratelimiter) expects a ratelimiter table", 0)
        end
    end

    local self = setmetatable({}, { __index = bot_index })
    self.ratelimiter = ratelimiter or {}
    self.intents = intents
    self.commands = {}
    self.command_descriptions = {}
    self.command_checks = {}
    self.cogs = {}
    self.extensions = {}
    self.listeners = {}
    self.http = nil
    self.prefixes = {}
    self.prefix = "!"
    self.application_commands = {}
    self.command_tree = CommandTree.new(nil)
    self.components = {}
    self.modals = {}
    self.modal_patterns = {}
    self.interactions = {}
    self.interaction_patterns = {}
    self.client = nil
    self.auto_sync_commands = true
    self.context_class = nil
    self.application_context_class = nil
    -- Optional initial presence, read by Bot:connect() when building the
    -- underlying Client. Set bot.status/bot.activity (a Game/Streaming/
    -- Activity/CustomActivity from lib/models/activity.lua) before
    -- Bot:run()/Bot:connect() to have it sent with IDENTIFY. Use
    -- Bot:change_presence for live updates after connecting.
    self.status = nil
    self.activity = nil
    if opts then
        if opts.prefix ~= nil then self.prefix = opts.prefix end
        if opts.owner_id ~= nil then self.owner_id = opts.owner_id end
        if opts.auto_sync_commands ~= nil then self.auto_sync_commands = opts.auto_sync_commands end
        if opts.status ~= nil then self.status = opts.status end
        if opts.activity ~= nil then self.activity = opts.activity end
    end
    return self
end

-- Opt-in helper: registers a "help" command that replies with the output
-- of generate_help_text. Not called automatically from Bot.new, since that
-- would add an entry into self.commands that callers did not ask for.
function Bot:register_help_command()
    self:register_command("help", function(message)
        local args = message.content:match("^%S+%s+(.*)$")
        local text = self:generate_help_text(args)
        if message.reply then
            message:reply(text)
        end
    end, self.prefix, "Shows this message")
    return self
end

-- Registers a prefix command. description is optional and only used to
-- populate the generated help command; existing callers that only pass
-- (name, func, prefix) keep working unchanged. checks is an optional list
-- of check tables (see commands.checks / commands.cooldown), each with a
-- .func(ctx) that returns true/false or raises (e.g. CommandOnCooldown).
function Bot:register_command(name, func, prefix, description, checks)
    if not self.commands[name] then
        self.commands[name] = func
        self.prefixes[name] = prefix
        self.command_descriptions[name] = description or ""
        self.command_checks[name] = checks or {}
    end
end

-- Registers a slash command, building an ApplicationCommand and adding it
-- to the command_tree so a later sync_commands() call registers it with
-- Discord. options.description, options.options, options.guild_ids and
-- options.callback are all optional.
function Bot:register_application_command(name, options)
    options = options or {}

    if not self.application_commands then
        self.application_commands = {}
    end
    self.application_commands[name] = {
        name = name,
        options = options.options or {},
    }

    local ApplicationCommand = require("../interactions/application_command")
    local cmd = ApplicationCommand.new(name, options.description or name, options.options)
    cmd.guild_ids = options.guild_ids
    cmd.callback = options.callback
    cmd.checks = options.checks or {}
    apply_command_options(cmd, options)

    self.command_tree:add(cmd)
    return cmd
end

-- Registers a SlashCommandGroup (see interactions.slash_command_group) so
-- its subcommands/subgroups are synced and dispatched the same way plain
-- application commands are.
function Bot:register_slash_command_group(group)
    self.command_tree:add(group)
    return group
end

-- Registers a bridge command: one callback that works as both a prefix
-- command and a slash command, mirrors pycord's ext.bridge bridge_command.
-- callback receives a BridgeContext (ctx.is_app, ctx:respond, ctx.followup)
-- instead of a raw Message or SlashCommandContext, so the same body works
-- either way. options.description, options.options, options.guild_ids and
-- options.checks are forwarded to the slash side; the prefix side shares
-- the same name/description and checks.
function Bot:bridge_command(name, options)
    options = options or {}
    local BridgeContext = require("../ext/bridge/bridge_context")
    local callback = options.callback

    self:register_command(name, function(message)
        local ctx = BridgeContext.new(message, "prefix")
        callback(ctx)
    end, self.prefix, options.description, options.checks)

    return self:register_application_command(name, {
        description = options.description,
        options = options.options,
        guild_ids = options.guild_ids,
        checks = options.checks,
        name_localizations = options.name_localizations,
        description_localizations = options.description_localizations,
        default_member_permissions = options.default_member_permissions,
        integration_types = options.integration_types,
        contexts = options.contexts,
        nsfw = options.nsfw,
        callback = function(slash_ctx)
            local ctx = BridgeContext.new(slash_ctx, "app")
            callback(ctx)
        end,
    })
end

-- Registers a bridge command group: a set of subcommands that work as both
-- "prefix groupname sub" and "/groupname sub", mirrors pycord's ext.bridge
-- bridge_group. options.callback, if given, is the group's own bare
-- invocation (see BridgeGroup:map_to to expose it as a slash subcommand too).
function Bot:bridge_group(name, options)
    local BridgeGroup = require("../ext/bridge/bridge_group")
    return BridgeGroup.new(self, name, options)
end

-- Registers a global (or guild-scoped) user context menu command, mirrors
-- pycord's @bot.user_command(). callback receives (ctx, member) where
-- member is the resolved target user/member from the interaction, matching
-- pycord's "User commands give a member param" contract.
function Bot:user_command(options)
    options = options or {}
    local ApplicationCommand = require("../interactions/application_command")

    local name = options.name
    if not name then
        error("Bot:user_command requires options.name", 0)
    end

    local cmd = ApplicationCommand.new(name, "")
    cmd.type = ApplicationCommand.TYPE_USER
    cmd.guild_ids = options.guild_ids
    cmd.checks = options.checks or {}
    apply_command_options(cmd, options)

    local user_callback = options.callback
    cmd.callback = function(ctx)
        user_callback(ctx, ctx.target_user)
    end

    self.command_tree:add(cmd)
    return cmd
end

-- Registers a global (or guild-scoped) message context menu command,
-- mirrors pycord's @bot.message_command(). callback receives (ctx, message)
-- where message is the resolved target message from the interaction.
function Bot:message_command(options)
    options = options or {}
    local ApplicationCommand = require("../interactions/application_command")

    local name = options.name
    if not name then
        error("Bot:message_command requires options.name", 0)
    end

    local cmd = ApplicationCommand.new(name, "")
    cmd.type = ApplicationCommand.TYPE_MESSAGE
    cmd.guild_ids = options.guild_ids
    cmd.checks = options.checks or {}
    apply_command_options(cmd, options)

    local message_callback = options.callback
    cmd.callback = function(ctx)
        message_callback(ctx, ctx.target_message)
    end

    self.command_tree:add(cmd)
    return cmd
end

-- Clears self.interactions (Bot:interaction custom_id callbacks) and
-- self.components (Bot:component Views), without touching command_tree
-- or self.commands. Called automatically once at the start of every
-- Bot:connect() (not on every gateway ready, which also fires on plain
-- reconnects and would otherwise drop live component/interaction routing
-- on a normal reconnect, not just on an intentional hot-reload). Safe to
-- call again manually too, e.g. mid-session before re-registering
-- bot:interaction/bot:component callbacks without a full reconnect.
function Bot:clear_interactions()
    self.interactions = {}
    self.interaction_patterns = {}
    self.modals = {}
    self.modal_patterns = {}
    self.components = {}
    return self
end

-- Fetches the application id if needed, then registers all pending
-- application commands with Discord. Must be called after connect().
function Bot:sync_commands()
    if not self.client then
        error("Bot:sync_commands called before connect()", 0)
    end

    local application_id = self.client:get_application_id()
    if not application_id then
        error("could not resolve application id for command sync", 0)
    end

    self.command_tree.http = self.http
    return self.command_tree:sync(application_id)
end

function Bot:unregister_command(name)
    self.commands[name] = nil
    self.prefixes[name] = nil
    self.command_descriptions[name] = nil
    self.command_checks[name] = nil
end

-- Runs every registered check for a command against ctx, in order.
-- Returns true if all checks pass. Lets check errors (e.g. CommandOnCooldown)
-- propagate to the caller, matching pycord's check-raises-on-failure model.
function Bot:run_checks(name, ctx)
    local checks = self.command_checks[name]
    if not checks then
        return true
    end

    for _, check in ipairs(checks) do
        if not check.func(ctx) then
            return false
        end
    end
    return true
end

-- Builds the context passed to prefix command callbacks, mirrors pycord's
-- Bot.get_context(message, cls=Context). By default this is just the raw
-- Message, unchanged (matching every existing dispatch_message caller).
-- Override by setting self.context_class to a table whose __index chain
-- ultimately falls back to reading straight from the message, or pass cls
-- explicitly to use a one-off class for a single call. cls is applied via
-- setmetatable's __index, so it can add new methods (e.g. ctx:tick()) while
-- existing fields (ctx.author, ctx.content, ...) keep reading through to
-- the underlying message.
function Bot:get_context(message, cls)
    cls = cls or self.context_class
    if not cls then
        return message
    end

    return setmetatable({}, {
        __index = function(_table, key)
            local from_cls = cls[key]
            if from_cls ~= nil then
                return from_cls
            end
            return message[key]
        end,
        __newindex = message,
    })
end

-- Builds the context passed to application (slash/context menu) command
-- callbacks, mirrors pycord's Bot.get_application_context(interaction,
-- cls=ApplicationContext). By default this is the standard
-- SlashCommandContext built by interactions.slash. Override by setting
-- self.application_context_class to a table (see interactions/slash.lua's
-- M.new contract for how context_class is applied) or pass cls explicitly.
function Bot:get_application_context(interaction, cls)
    cls = cls or self.application_context_class
    local slash = require("../interactions/slash")
    return slash.new(interaction, self, cls)
end

function Bot:on(event, callback)
    if not self.listeners[event] then
        self.listeners[event] = {}
    end
    table.insert(self.listeners[event], callback)
    return self
end

-- Sugar for bot:on("message_create", callback). Fires for every message
-- the gateway sees, prefix commands included, not just unmatched ones.
function Bot:on_message(callback)
    return self:on("message_create", callback)
end

function Bot:emit(event, ...)
    if self.listeners[event] then
        local callbacks = {}
        for i, callback in ipairs(self.listeners[event]) do callbacks[i] = callback end
        local args = { n = select("#", ...), ... }
        for _, callback in ipairs(callbacks) do
            event_dispatch.run(callback, args, function(err)
                local error_handlers = self.listeners.event_error or self.listeners.error
                if event ~= "error" and event ~= "event_error" and error_handlers and #error_handlers > 0 then
                    for _, handler in ipairs(error_handlers) do
                        local handled, handler_err = pcall(handler, event, err)
                        if not handled and io and io.stderr then io.stderr:write(debug.traceback(tostring(handler_err), 2), "\n") end
                    end
                elseif io and io.stderr then
                    io.stderr:write(debug.traceback(tostring(err), 2), "\n")
                end
            end)
        end
    end
    return self
end

-- Waits for the next occurrence of event_name matching check, mirrors
-- pycord's bot.wait_for(event, check, timeout). This codebase has no
-- async/await or coroutine-driven event loop, so unlike pycord this is
-- callback-based rather than awaitable: opts.callback(...) fires with the
-- event's arguments once check(...) returns true, and opts.on_timeout()
-- fires (with a TimeoutError) if opts.timeout seconds pass first with no
-- match. check is optional (defaults to always matching); timeout is
-- optional (defaults to no timeout, waits forever). Returns a cancel()
-- function that removes the listener and any pending timer early.
function Bot:wait_for(event_name, opts)
    opts = opts or {}
    local check = opts.check or function() return true end
    local callback = opts.callback
    local on_timeout = opts.on_timeout

    if not self.listeners[event_name] then
        self.listeners[event_name] = {}
    end

    local done = false
    local listener
    local timer_handle

    local function cleanup()
        done = true
        local listeners = {}
        for i, l in ipairs(self.listeners[event_name]) do listeners[i] = l end
        for i, l in ipairs(listeners) do
            if l == listener then
                table.remove(self.listeners[event_name], i)
                break
            end
        end
        if timer_handle then
            timer_handle:stop()
            timer_handle:close()
            timer_handle = nil
        end
    end

    listener = function(...)
        if done then
            return
        end
        if check(...) then
            cleanup()
            if callback then
                callback(...)
            end
        end
    end
    table.insert(self.listeners[event_name], listener)

    if opts.timeout then
        if uv and uv.new_timer then
            timer_handle = uv.new_timer()
            timer_handle:start(math.floor(opts.timeout * 1000), 0, function()
                if done then
                    return
                end
                cleanup()
                if on_timeout then
                    local errors = require("../core/errors")
                    on_timeout(errors.TimeoutError.new("Timed out waiting for " .. event_name))
                end
            end)
        end
    end

    return cleanup
end

function Bot:add_cog(cog)
    if not self.cogs[cog.name] then
        self.cogs[cog.name] = cog
    end
end

function Bot:remove_cog(cog)
    self.cogs[cog.name] = nil
end

local function copy_table(value)
    local copy = {}
    for key, item in pairs(value) do
        copy[key] = item
    end
    return copy
end

local function extension_snapshot(bot)
    return {
        commands = copy_table(bot.commands),
        command_descriptions = copy_table(bot.command_descriptions),
        command_checks = copy_table(bot.command_checks),
        cogs = copy_table(bot.cogs),
        listeners = copy_table(bot.listeners),
        prefixes = copy_table(bot.prefixes),
        application_commands = copy_table(bot.application_commands),
        components = copy_table(bot.components),
        modals = copy_table(bot.modals),
        modal_patterns = copy_table(bot.modal_patterns),
        interactions = copy_table(bot.interactions),
        interaction_patterns = copy_table(bot.interaction_patterns),
        tree_commands = copy_table(bot.command_tree.commands),
    }
end

local function restore_extension_snapshot(bot, snapshot)
    bot.commands = snapshot.commands
    bot.command_descriptions = snapshot.command_descriptions
    bot.command_checks = snapshot.command_checks
    bot.cogs = snapshot.cogs
    bot.listeners = snapshot.listeners
    bot.prefixes = snapshot.prefixes
    bot.application_commands = snapshot.application_commands
    bot.components = snapshot.components
    bot.modals = snapshot.modals
    bot.modal_patterns = snapshot.modal_patterns
    bot.interactions = snapshot.interactions
    bot.interaction_patterns = snapshot.interaction_patterns
    bot.command_tree.commands = snapshot.tree_commands
end

function Bot:load_extension(name)
    if type(name) ~= "string" or name == "" then
        error("Bot:load_extension requires a module name", 0)
    end
    if self.extensions[name] then
        error("Extension is already loaded: " .. name, 0)
    end

    local ok, extension = pcall(require, name)
    if not ok then
        error("Failed to load extension " .. name .. ": " .. tostring(extension), 0)
    end
    if type(extension) ~= "table" or type(extension.setup) ~= "function" then
        package.loaded[name] = nil
        error("Extension " .. name .. " must return a table with setup(bot)", 0)
    end

    local snapshot = extension_snapshot(self)
    local setup_ok, cleanup = pcall(extension.setup, self)
    if not setup_ok then
        restore_extension_snapshot(self, snapshot)
        package.loaded[name] = nil
        error("Failed to set up extension " .. name .. ": " .. tostring(cleanup), 0)
    end

    self.extensions[name] = {
        module = extension,
        snapshot = snapshot,
        cleanup = type(cleanup) == "function" and cleanup or nil,
    }
    return extension
end

function Bot:unload_extension(name)
    local loaded = self.extensions[name]
    if not loaded then
        error("Extension is not loaded: " .. tostring(name), 0)
    end

    local teardown = loaded.module.teardown or loaded.cleanup
    local ok, err = true, nil
    if teardown then
        ok, err = pcall(teardown, self)
    end
    restore_extension_snapshot(self, loaded.snapshot)
    self.extensions[name] = nil
    package.loaded[name] = nil
    if not ok then
        error("Failed to tear down extension " .. name .. ": " .. tostring(err), 0)
    end
    return true
end

function Bot:reload_extension(name)
    self:unload_extension(name)
    return self:load_extension(name)
end

function Bot:get_command(name)
    return self.commands[name]
end

function Bot:get_commands()
    return self.commands
end

function Bot:get_member(guild_id, user_id)
    if not self.client then
        return nil
    end
    return self.client:get_member(guild_id, user_id)
end

function Bot:get_user(user_id)
    if self.client and self.client.rest then
        return self.client.rest:get_user(user_id)
    end
    if self.http then
        return self.http:get("/users/" .. user_id)
    end
    return nil
end

-- Returns a raw channel payload by ID, mirrors Client:get_channel (cache
-- first, then REST fallback). nil if the bot has no client yet.
function Bot:get_channel(channel_id)
    if not self.client then
        return nil
    end
    return self.client:get_channel(channel_id)
end

function Bot:get_role(guild_id, role_id)
    if not self.client then
        return nil
    end
    return self.client:get_role(guild_id, role_id)
end

-- Fetches Discord's built-in default soundboard sounds (not guild-specific),
-- mirrors pycord's Bot.fetch_default_sounds(). GET /soundboard-default-sounds.
function Bot:fetch_default_sounds()
    if not self.http then
        error("Bot has no http client, call Bot:run() or Bot:connect() first", 0)
    end

    local Route = require("../http/route")
    local Sound = require("../models/sound")
    local route = Route.new(self.http)
    local response = route:get_default_sounds()

    local items = response and response.items or response or {}
    local sounds = {}
    for i, sound_data in ipairs(items) do
        sounds[i] = Sound.new(sound_data, nil, self.http)
    end
    return sounds
end

-- Returns the voice channel id a member is currently in, built from
-- VOICE_STATE_UPDATE dispatch events. nil if the member is not known to
-- be in voice (never seen, since left, or the gateway hasn't been
-- started yet). Requires the GUILD_VOICE_STATES intent.
function Bot:get_voice_channel_id(guild_id, user_id)
    if not self.client then
        return nil
    end
    return self.client:get_voice_channel_id(guild_id, user_id)
end

-- Convenience for prefix commands: the voice channel id the message's
-- author is currently in, in the message's guild. nil in DMs or if the
-- author is not in a voice channel.
function Bot:get_author_voice_channel_id(message)
    if not message or not message.guild_id or not message.author then
        return nil
    end
    return self:get_voice_channel_id(message.guild_id, message.author.id)
end

-- Delegates to Client:change_presence, see its doc comment in
-- lib/models/client.lua for opts fields (status/activity/shard_id).
-- Requires Bot:run()/Bot:connect() to already have been called. For
-- the presence a bot connects with initially, set bot.status/
-- bot.activity before calling Bot:run()/Bot:connect() instead.
function Bot:change_presence(opts)
    if not self.client then
        error("Bot has no client, call Bot:run() or Bot:connect() first", 0)
    end
    return self.client:change_presence(opts)
end

-- Registers a prefix command by name with its callback, mirrors register_command
-- but matches the README/examples calling convention: client:command(name, fn)
function Bot:command(name, func, description)
    self:register_command(name, func, self.prefix, description)
    return self
end

-- Registers a slash command, mirrors register_application_command but matches
-- the README/examples calling convention: client:slash_command(name, options)
function Bot:slash_command(name, options)
    return self:register_application_command(name, options)
end

-- Registers a View (from ui.view) so its buttons/selects route through
-- Bot:interaction when an INTERACTION_CREATE dispatch matches a custom_id.
function Bot:component(view)
    table.insert(self.components, view)
    if type(view) == "table" and type(view.start_timeout) == "function" then
        view:start_timeout()
    end
    return self
end

-- Registers a callback for a specific custom_id, invoked when a component
-- interaction or modal submit with that custom_id is dispatched.
function Bot:add_modal(modal_or_id, callback)
    if type(modal_or_id) == "string" and type(callback) == "function" then
        local modal = {
            custom_id = modal_or_id,
            on_submit = callback,
            stopped = false,
        }
        if modal_or_id:find("*", 1, true) then
            upsert_pattern_entry(self.modal_patterns, modal_or_id, { modal = modal })
        else
            self.modals[modal_or_id] = modal
        end
    elseif type(modal_or_id) == "table" and type(modal_or_id.custom_id) == "string" then
        if modal_or_id.custom_id:find("*", 1, true) then
            upsert_pattern_entry(self.modal_patterns, modal_or_id.custom_id, { modal = modal_or_id })
        else
            self.modals[modal_or_id.custom_id] = modal_or_id
        end
    end
    return self
end

function Bot:interaction(custom_id, callback)
    if type(custom_id) == "string" and custom_id:find("*", 1, true) then
        if callback == nil then
            remove_pattern_entry(self.interaction_patterns, custom_id)
        else
            upsert_pattern_entry(self.interaction_patterns, custom_id, { callback = callback })
        end
    else
        self.interactions[custom_id] = callback
    end
    return self
end

local function build_dispatch_args(ctx, captures)
    if not captures or #captures == 0 then
        return { n = 1, ctx }
    end
    local args = { n = 1 + #captures, ctx }
    for i, cap in ipairs(captures) do
        args[i + 1] = cap
    end
    return args
end

-- Dispatches an incoming interaction payload to the matching registered
-- callback, looked up by custom_id.
function Bot:dispatch_interaction(interaction)
    if not interaction then
        return false
    end

    if interaction.type == 4 then
        return self.command_tree:dispatch_autocomplete(interaction, self)
    end

    if interaction.type == 2 and interaction.data then
        local cmd, checks = self.command_tree:resolve(interaction)
        if cmd and cmd.callback then
            local ctx = self:get_application_context(interaction)

            local ok, err = pcall(function()
                for _, check in ipairs(checks or {}) do
                    if not check.func(ctx) then
                        return
                    end
                end
                cmd.callback(ctx)
            end)

            if not ok then
                self:emit("application_command_error", ctx, err)
            end
            return true
        end
    end

    -- Discord sends custom_id inside interaction.data.custom_id for
    -- MESSAGE_COMPONENT interactions, never on the interaction's top level.
    local custom_id = interaction.data and interaction.data.custom_id
    if type(custom_id) == "string" and custom_id ~= "" then
        local ComponentContext = require("../interactions/component_context")
        local ctx = ComponentContext.new(interaction, self)

        if interaction.type == 5 then
            local modal = self.modals and self.modals[custom_id]
            if modal and not modal.stopped and modal.on_submit then
                event_dispatch.run(modal.on_submit, { n = 1, ctx }, function(err)
                    self:emit("event_error", "modal_submit", err)
                end)
                return true
            end
            local modal_entry, modal_captures = match_pattern_entry(self.modal_patterns, custom_id, function(entry)
                return entry.modal and not entry.modal.stopped and entry.modal.on_submit ~= nil
            end)
            if modal_entry then
                ctx.matches = modal_captures
                ctx.match = modal_captures[1]
                event_dispatch.run(modal_entry.modal.on_submit, build_dispatch_args(ctx, modal_captures), function(err)
                    self:emit("event_error", "modal_submit", err)
                end)
                return true
            end
            if self.interactions[custom_id] then
                event_dispatch.run(self.interactions[custom_id], { n = 1, ctx }, function(err)
                    self:emit("event_error", "modal_submit", err)
                end)
                return true
            end
            local inter_entry, inter_captures = match_pattern_entry(self.interaction_patterns, custom_id, function(entry)
                return entry.callback ~= nil
            end)
            if inter_entry then
                ctx.matches = inter_captures
                ctx.match = inter_captures[1]
                event_dispatch.run(inter_entry.callback, build_dispatch_args(ctx, inter_captures), function(err)
                    self:emit("event_error", "modal_submit", err)
                end)
                return true
            end
            return false
        end

        for _, view in ipairs(self.components) do
            if not view.stopped then
                local item = view:find_item(custom_id)
                if item and item.callback then
                    event_dispatch.run(item.callback, { n = 1, ctx }, function(err)
                        self:emit("event_error", "component_interaction", err)
                    end)
                    return true
                end
            end
        end

        if self.interactions[custom_id] then
            event_dispatch.run(self.interactions[custom_id], { n = 1, ctx }, function(err)
                self:emit("event_error", "interaction", err)
            end)
            return true
        end

        local inter_entry, inter_captures = match_pattern_entry(self.interaction_patterns, custom_id, function(entry)
            return entry.callback ~= nil
        end)
        if inter_entry then
            ctx.matches = inter_captures
            ctx.match = inter_captures[1]
            event_dispatch.run(inter_entry.callback, build_dispatch_args(ctx, inter_captures), function(err)
                self:emit("event_error", "interaction", err)
            end)
            return true
        end
    end
    return false
end

-- Builds an Embed model, mirrors client:embed(...) used in examples.
function Bot.embed(_self, data)
    return Embed.new(data)
end

-- Edits a message via PATCH /channels/{channel_id}/messages/{message_id}.
-- guild_id is accepted for API symmetry with examples but is not part of the route.
function Bot:edit_message(_guild_id, channel_id, message_id, payload)
    if not self.http then
        error("Bot has no http client, call Bot:run() or Bot:connect() first", 0)
    end
    if self.client and self.client.rest then
        return self.client.rest:edit_message(channel_id, message_id, payload)
    end
    local endpoint = "/channels/" .. channel_id .. "/messages/" .. message_id
    return self.http:patch(endpoint, payload)
end

-- Connects the underlying gateway/http client without blocking, useful in tests.
function Bot:connect()
    if not self.token then
        error("Bot:connect() requires a token from Bot:run(token)", 0)
    end
    -- Runs once per Bot:connect() call, unlike the "ready" handler below
    -- which fires again on every gateway reconnect. Clears any
    -- interaction/component callbacks left over from a previous
    -- connect() in the same process (hot-reload flows that call
    -- Bot:connect() again), so re-running setup code doesn't stack new
    -- bot:interaction/bot:component registrations on top of stale ones.
    if self.client then
        self:clear_interactions()
    end

    local Client = require("../models/client")
    self.client = Client.new(self.token, self.ratelimiter, self.intents, {
        status = self.status,
        activity = self.activity,
    })
    self.client:_create_http()
    self.http = self.client.http

    self._commands_synced = false
    self.client:on("ready", function()
        if self.auto_sync_commands and not self._commands_synced then
            self._commands_synced = true
            self:sync_commands()
        end
        self:emit("ready")
    end)

    self.client:on("interaction_create", function(interaction)
        self:dispatch_interaction(interaction)
    end)

    self.client:on("message_create", function(message)
        self:dispatch_message(message)
        self:emit("message_create", message)
    end)

    -- Forward voice gateway events, needed by voice/Lavalink integrations
    -- to build the voiceUpdate payload.
    for _, event_name in ipairs({ "voice_state_update", "voice_server_update" }) do
        self.client:on(event_name, function(...)
            self:emit(event_name, ...)
        end)
    end

    -- Forward shard lifecycle events so bot:on("shard_ready", ...) and
    -- bot:event("shard_ready")(...) work the same way "ready" does.
    local forwarded_events = {
        "shard_ready", "shard_error", "shard_disconnect",
        "message_update", "message_delete", "message_delete_bulk",
        "message_reaction_add", "message_reaction_remove",
        "message_reaction_remove_all", "message_reaction_remove_emoji",
        "presence_update", "typing_start", "user_update",
        "guild_create", "guild_update", "guild_delete",
        "guild_member_add", "guild_member_update", "guild_member_remove", "guild_members_chunk",
        "guild_role_create", "guild_role_update", "guild_role_delete",
        "guild_ban_add", "guild_ban_remove",
        "guild_emojis_update", "guild_stickers_update",
        "guild_integrations_update", "integration_create", "integration_update", "integration_delete",
        "guild_scheduled_event_create", "guild_scheduled_event_update", "guild_scheduled_event_delete",
        "guild_scheduled_event_user_add", "guild_scheduled_event_user_remove",
        "channel_create", "channel_update", "channel_delete", "channel_pins_update",
        "thread_create", "thread_update", "thread_delete", "thread_list_sync",
        "thread_member_update", "thread_members_update",
        "webhooks_update", "invite_create", "invite_delete",
        "automod_rule_create", "automod_rule_update", "automod_rule_delete", "automod_action_execution",
        "message_poll_vote_add", "message_poll_vote_remove",
        "stage_instance_create", "stage_instance_update", "stage_instance_delete",
        "guild_soundboard_sound_create", "guild_soundboard_sound_update",
        "guild_soundboard_sound_delete", "guild_soundboard_sounds_update",
        "audit_log_entry_create",
        "entitlement_create", "entitlement_update", "entitlement_delete",
        "subscription_create", "subscription_update", "subscription_delete",
        "voice_channel_effect_send", "voice_channel_status_update",
        "application_command_permissions_update",
    }
    for _, event_name in ipairs(forwarded_events) do
        self.client:on(event_name, function(...)
            self:emit(event_name, ...)
        end)
    end

    return self
end

-- Builds a plain text help message. With no argument, lists every
-- registered command with its one line description, sorted by name.
-- With a command name, shows that command's description, prefix and
-- aliases (if it was registered through a Command object).
function Bot:generate_help_text(command_name)
    if command_name and command_name ~= "" then
        local func = self.commands[command_name]
        if not func then
            return "No command called \"" .. command_name .. "\" found."
        end

        local description = self.command_descriptions[command_name] or ""
        local prefix = self.prefixes[command_name] or self.prefix
        local lines = { prefix .. command_name }
        if description ~= "" then
            table.insert(lines, description)
        end
        return table.concat(lines, "\n")
    end

    local names = {}
    for name in pairs(self.commands) do
        table.insert(names, name)
    end
    table.sort(names)

    local lines = {}
    for _, name in ipairs(names) do
        local prefix = self.prefixes[name] or self.prefix
        local description = self.command_descriptions[name] or ""
        if description ~= "" then
            table.insert(lines, prefix .. name .. ", " .. description)
        else
            table.insert(lines, prefix .. name)
        end
    end

    return table.concat(lines, "\n")
end

-- Parses a prefix command out of an incoming Message and invokes its callback.
-- Tries a two word "group sub" match first (for Bot:bridge_group subcommands,
-- registered as "group sub"), falling back to a single word match.
function Bot:dispatch_message(message)
    if message.author and message.author.bot then
        return false
    end

    if type(message.content) ~= "string" then
        return false
    end

    local rest
    if message.content:sub(1, #self.prefix) == self.prefix then
        rest = message.content:sub(#self.prefix + 1)
    else
        for cmd_name, custom_prefix in pairs(self.prefixes or {}) do
            if custom_prefix and custom_prefix ~= "" and message.content:sub(1, #custom_prefix) == custom_prefix then
                local after = message.content:sub(#custom_prefix + 1)
                local two = after:match("^(%S+%s+%S+)")
                local one = after:match("^(%S+)")
                if two == cmd_name or one == cmd_name then
                    rest = after
                    break
                end
            end
        end
        if not rest then
            return false
        end
    end
    local first, second = rest:match("^(%S+)%s+(%S+)")
    local name

    if first and second and self.commands[first .. " " .. second] then
        name = first .. " " .. second
    else
        name = rest:match("^(%S+)")
    end

    if not name then
        return false
    end

    local func = self.commands[name]
    if not func then
        return false
    end

    local ok, err = pcall(function()
        local ctx = self:get_context(message)
        if not self:run_checks(name, ctx) then
            return
        end
        func(ctx)
    end)

    if not ok then
        self:emit("command_error", message, err)
    end

    return true
end

-- Connects and starts the gateway loop, mirrors client:run(token) in README/examples.
function Bot:run(token)
    if type(token) ~= "string" or token == "" then
        error("Bot:run(token) requires a bot token", 0)
    end
    self.token = token
    local ok, err = pcall(function()
        self:connect()
        self.client:start_gateway()
    end)
    if not ok then
        error(err, 0)
    end
    return self
end

return Bot
