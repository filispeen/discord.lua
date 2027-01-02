-- lib/commands/bot.lua
-- Bot class for ext.commands

local class = require("../core/class")
local Embed = require("../models/embed")
local CommandTree = require("../interactions/command_tree")
local uv = require("../core/luv_compat")
local event_dispatch = require("../core/event_dispatch")
local enums = require("../core/enums")
local Cog = require("./cog")
local unpack = rawget(table, "unpack") or unpack
local string_byte = string.byte
local string_sub = string.sub
local string_find = string.find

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

local function invoke_command(self, name, func, message)
    local ctx = self:get_context(message)
    if not self:run_checks(name, ctx) then
        return
    end
    func(ctx)
end

local function recompute_command_flags(self)
    local has_multiword = false
    local has_custom = false
    local default_prefix = self.prefix
    for cmd_name in pairs(self.commands) do
        if type(cmd_name) == "string" and string_find(cmd_name, "%s") then
            has_multiword = true
        end
        local p = self.prefixes[cmd_name]
        if p ~= nil and p ~= "" and p ~= default_prefix then
            has_custom = true
        end
    end
    self._has_multiword_commands = has_multiword
    self._has_custom_prefixes = has_custom
    self._prefix_snapshot = default_prefix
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

    local self = setmetatable({}, { __index = bot_index, _parent = Bot })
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
    self._has_multiword_commands = false
    self._has_custom_prefixes = false
    self.application_commands = {}
    self.command_tree = CommandTree.new(nil)
    self.components = {}
    self.modals = {}
    self.modal_patterns = {}
    self.interactions = {}
    self.interaction_patterns = {}
    self._owner_stack = {}
    self._command_owners = {}
    self._app_command_owners = {}
    self._listener_owners = {}
    self._interaction_owners = {}
    self._modal_owners = {}
    self._component_owners = {}
    self._owned_tasks = {}
    self._owned_cleanups = {}
    self._cog_owners = {}
    self._cog_module_paths = {}
    self._extension_file_paths = {}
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
    self._prefix_snapshot = self.prefix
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
function Bot:_current_owner()
    return self._owner_stack and self._owner_stack[#self._owner_stack] or nil
end

function Bot:_track_task(loop)
    local owner = self:_current_owner()
    if owner then
        self._owned_tasks[owner] = self._owned_tasks[owner] or {}
        table.insert(self._owned_tasks[owner], loop)
    end
end

function Bot:_remove_listener(event_name, callback)
    local list = self.listeners[event_name]
    if list then
        for i = #list, 1, -1 do
            if list[i] == callback then
                if #list == 1 then
                    self.listeners[event_name] = nil
                else
                    local next_list = {}
                    local n = 0
                    for j = 1, #list do
                        if j ~= i then
                            n = n + 1
                            next_list[n] = list[j]
                        end
                    end
                    self.listeners[event_name] = next_list
                end
                break
            end
        end
    end
    for i = #self._listener_owners, 1, -1 do
        local entry = self._listener_owners[i]
        if entry.event == event_name and entry.callback == callback then
            table.remove(self._listener_owners, i)
            break
        end
    end
end

function Bot:register_command(name, func, prefix, description, checks)
    if not self.commands[name] then
        self.commands[name] = func
        self.prefixes[name] = prefix
        self.command_descriptions[name] = description or ""
        self.command_checks[name] = checks
        if type(name) == "string" and string_find(name, "%s") then
            self._has_multiword_commands = true
        end
        if prefix ~= nil and prefix ~= "" and (prefix ~= self.prefix or prefix ~= self._prefix_snapshot) then
            self._has_custom_prefixes = true
        end
        local owner = self:_current_owner()
        if owner then
            self._command_owners[name] = owner
        end
    end
end

-- Registers a slash command, building an ApplicationCommand and adding it
-- to the command_tree so a later sync_commands() call registers it with
-- Discord. options.description, options.options, options.guild_ids and
-- options.callback are all optional.
function Bot:register_application_command(name, options)
    options = options or {}

    local ApplicationCommand = require("../interactions/application_command")
    local cmd = ApplicationCommand.new(name, options.description or name, options.options)
    cmd.guild_ids = options.guild_ids
    cmd.callback = options.callback
    cmd.checks = options.checks or {}
    local owner = self:_current_owner()
    if owner then
        cmd._owner = owner
    end
    apply_command_options(cmd, options)

    self.command_tree:add(cmd)
    if not self.application_commands then
        self.application_commands = {}
    end
    self.application_commands[name] = {
        name = name,
        options = options.options or {},
    }
    self._app_command_owners[name] = owner
    return cmd
end

-- Registers a SlashCommandGroup (see interactions.slash_command_group) so
-- its subcommands/subgroups are synced and dispatched the same way plain
-- application commands are.
function Bot:register_slash_command_group(group)
    local owner = self:_current_owner()
    if owner then
        group._owner = owner
    end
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
    local owner = self:_current_owner()
    if owner then
        cmd._owner = owner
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
    local owner = self:_current_owner()
    if owner then
        cmd._owner = owner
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
    self._interaction_owners = {}
    self.modals = {}
    self.modal_patterns = {}
    self._modal_owners = {}
    self.components = {}
    self._component_owners = {}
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
    self._command_owners[name] = nil
    recompute_command_flags(self)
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

local default_run_checks = Bot.run_checks
local default_get_context = Bot.get_context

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

local function copy_array(src)
    local dst = {}
    for i = 1, #src do
        dst[i] = src[i]
    end
    return dst
end

function Bot:on(event, callback)
    local existing = self.listeners[event]
    if not existing then
        self.listeners[event] = { callback }
    else
        local next_list = copy_array(existing)
        next_list[#next_list + 1] = callback
        self.listeners[event] = next_list
    end
    local owner = self:_current_owner()
    if owner then
        table.insert(self._listener_owners, {
            event = event,
            callback = callback,
            owner = owner,
        })
    end
    return self
end

-- Sugar for bot:on("message_create", callback). Fires for every message
-- the gateway sees, prefix commands included, not just unmatched ones.
function Bot:on_message(callback)
    return self:on("message_create", callback)
end

local function report_bot_event_error(self, event, err)
    local error_handlers = self.listeners.event_error or self.listeners.error
    if event ~= "error" and event ~= "event_error" and error_handlers and #error_handlers > 0 then
        for i = 1, #error_handlers do
            local handled, handler_err = pcall(error_handlers[i], event, err)
            if not handled and io and io.stderr then io.stderr:write(debug.traceback(tostring(handler_err), 2), "\n") end
        end
    elseif io and io.stderr then
        io.stderr:write(debug.traceback(tostring(err), 2), "\n")
    end
end

function Bot:emit(event, ...)
    local callbacks = self.listeners[event]
    if not callbacks or #callbacks == 0 then
        return self
    end
    local n = select("#", ...)
    local a1, a2, args
    if n == 1 then
        a1 = ...
    elseif n == 2 then
        a1, a2 = ...
    elseif n > 2 then
        args = { n = n, ... }
    end
    local report = function(err)
        report_bot_event_error(self, event, err)
    end
    for i = 1, #callbacks do
        local callback = callbacks[i]
        if n == 0 then
            event_dispatch.run0(callback, report)
        elseif n == 1 then
            event_dispatch.run1(callback, a1, report)
        elseif n == 2 then
            event_dispatch.run2(callback, a1, a2, report)
        else
            event_dispatch.run(callback, args, report)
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

    local done = false
    local listener
    local timer_handle

    local function cleanup()
        done = true
        local existing = self.listeners[event_name]
        if existing then
            for i = 1, #existing do
                if existing[i] == listener then
                    if #existing == 1 then
                        self.listeners[event_name] = {}
                    else
                        local next_list = copy_array(existing)
                        table.remove(next_list, i)
                        self.listeners[event_name] = next_list
                    end
                    break
                end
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
    local existing = self.listeners[event_name]
    if not existing then
        self.listeners[event_name] = { listener }
    else
        local next_list = copy_array(existing)
        next_list[#next_list + 1] = listener
        self.listeners[event_name] = next_list
    end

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

    local owner = self:_current_owner()
    if owner then
        table.insert(self._owned_cleanups, { owner = owner, cleanup = cleanup })
    end

    return cleanup
end

local function is_absolute_path(path)
    return path:sub(1, 1) == "/" or path:sub(1, 1) == "\\" or path:match("^[A-Za-z]:[/\\]") ~= nil
end

local function list_directory(dir)
    local fs_ok, fs = pcall(require, "fs")
    if fs_ok and type(fs) == "table" and type(fs.readdirSync) == "function" then
        local ok, entries, fs_err = pcall(fs.readdirSync, dir)
        if not ok or type(entries) ~= "table" then
            error("Failed to read cogs directory '" .. tostring(dir) .. "': " .. tostring(fs_err or entries), 0)
        end
        return entries
    end

    local uv_ok, fs_scandir = pcall(function()
        return uv and uv.fs_scandir
    end)
    if uv_ok and type(fs_scandir) == "function" then
        local req, err = fs_scandir(dir)
        if not req then
            error("Failed to read cogs directory '" .. tostring(dir) .. "': " .. tostring(err), 0)
        end
        local entries = {}
        while true do
            local name = uv.fs_scandir_next(req)
            if not name then break end
            table.insert(entries, name)
        end
        return entries
    end

    local sep = package.config and package.config:sub(1, 1) or "/"
    local cmd
    if sep == "\\" then
        if dir:find('"', 1, true) then
            error("Invalid cogs directory path: " .. tostring(dir), 0)
        end
        local win_dir = dir:gsub("/", "\\")
        cmd = 'if exist "' .. win_dir .. '\\*" (dir /b "' .. win_dir .. '") else (echo __DISCORD_LUA_MISSING_DIR__)'
    else
        local escaped = dir:gsub("'", "'\\''")
        cmd = "if [ -d '" .. escaped .. "' ]; then ls -1A '" .. escaped .. "'; else echo __DISCORD_LUA_MISSING_DIR__; fi"
    end
    local pipe = io.popen(cmd, "r")
    if not pipe then
        error("Failed to read cogs directory '" .. tostring(dir) .. "'", 0)
    end
    local entries = {}
    for line in pipe:lines() do
        if line == "__DISCORD_LUA_MISSING_DIR__" then
            pipe:close()
            error("Cogs directory does not exist: " .. tostring(dir), 0)
        end
        if line ~= "" then
            table.insert(entries, line)
        end
    end
    pipe:close()
    return entries
end

local function is_module_not_found(err, target)
    local msg = tostring(err)
    if msg:find("module '" .. target .. "' not found", 1, true) then
        return true
    end
    if msg:find("No such module '" .. target .. "'", 1, true) then
        return true
    end
    if msg:find('No such module "' .. target .. '"', 1, true) then
        return true
    end
    return false
end

local function get_cwd_safe()
    local ok, cwd = pcall(function()
        if uv and type(uv.cwd) == "function" then
            return uv.cwd()
        end
        return nil
    end)
    if ok and type(cwd) == "string" and cwd ~= "" then
        return cwd:gsub("[/\\]+$", "")
    end
    return nil
end

local function load_cog_module(module_path, file_path, absolute)
    local candidates = {}
    if absolute then
        if package.loaded[file_path] ~= nil then
            return package.loaded[file_path], file_path
        end
        if package.loaded[module_path] ~= nil then
            return package.loaded[module_path], module_path
        end
        table.insert(candidates, file_path)
        table.insert(candidates, module_path)
    else
        local cwd = get_cwd_safe()
        if cwd then
            local rel_clean = file_path:gsub("^%.[/\\]+", "")
            local abs_file = cwd .. "/" .. rel_clean
            local abs_stem = abs_file:sub(1, -5)
            table.insert(candidates, abs_file)
            table.insert(candidates, abs_stem)
        end
        table.insert(candidates, module_path)
    end

    for _, target in ipairs(candidates) do
        local ok, mod = pcall(require, target)
        if ok then
            return mod, target
        end
        if not is_module_not_found(mod, target) then
            error("Failed to load cog file '" .. file_path .. "': " .. tostring(mod), 0)
        end
    end

    local chunk, load_err = loadfile(file_path)
    if not chunk then
        error("Failed to load cog file '" .. file_path .. "': " .. tostring(load_err), 0)
    end
    local ok, mod = pcall(chunk)
    if not ok then
        error("Failed to execute cog file '" .. file_path .. "': " .. tostring(mod), 0)
    end
    if mod ~= nil then
        package.loaded[module_path] = mod
    end
    return mod, module_path
end

function Bot:_remove_resources_by_owner(owner)
    if not owner then
        return
    end

    -- 1. Stop and clear owned tasks
    local owned_tasks = self._owned_tasks[owner]
    if owned_tasks then
        for _, loop in ipairs(owned_tasks) do
            if type(loop) == "table" then
                if type(loop.cancel) == "function" then
                    pcall(loop.cancel, loop)
                elseif type(loop.stop) == "function" then
                    pcall(loop.stop, loop)
                end
            end
        end
        self._owned_tasks[owner] = nil
    end

    -- 2. Remove any cogs owned by this owner (e.g. added during extension setup)
    local owned_cogs = {}
    for cog_name, cog_owner in pairs(self._cog_owners) do
        if cog_owner == owner then
            table.insert(owned_cogs, cog_name)
        end
    end
    for _, cog_name in ipairs(owned_cogs) do
        self:remove_cog(cog_name)
    end

    -- 3. Remove owned prefix commands
    local owned_cmds = {}
    for cmd_name, cmd_owner in pairs(self._command_owners) do
        if cmd_owner == owner then
            table.insert(owned_cmds, cmd_name)
        end
    end
    for _, cmd_name in ipairs(owned_cmds) do
        self:unregister_command(cmd_name)
    end

    -- 1b. Run owned cleanups (e.g. wait_for listeners/timers)
    for i = #self._owned_cleanups, 1, -1 do
        local entry = self._owned_cleanups[i]
        if entry.owner == owner then
            pcall(entry.cleanup)
            table.remove(self._owned_cleanups, i)
        end
    end

    -- 4. Remove owned application commands and slash groups, then resync flat map
    self.command_tree:remove_by_owner(owner)
    local remaining_by_name = {}
    for _, cmd in ipairs(self.command_tree.commands or {}) do
        if cmd.name then
            remaining_by_name[cmd.name] = cmd
        end
    end
    local owned_app_cmds = {}
    for cmd_name, cmd_owner in pairs(self._app_command_owners) do
        if cmd_owner == owner then
            table.insert(owned_app_cmds, cmd_name)
        end
    end
    for _, cmd_name in ipairs(owned_app_cmds) do
        local remaining = remaining_by_name[cmd_name]
        if remaining then
            self.application_commands[cmd_name] = {
                name = remaining.name,
                options = remaining.options or {},
            }
            self._app_command_owners[cmd_name] = remaining._owner
        else
            self.application_commands[cmd_name] = nil
            self._app_command_owners[cmd_name] = nil
        end
    end

    -- 5. Remove owned event listeners
    for i = #self._listener_owners, 1, -1 do
        local entry = self._listener_owners[i]
        if entry.owner == owner then
            local list = self.listeners[entry.event]
            if list then
                for j = #list, 1, -1 do
                    if list[j] == entry.callback then
                        if #list == 1 then
                            self.listeners[entry.event] = nil
                        else
                            local next_list = copy_array(list)
                            table.remove(next_list, j)
                            self.listeners[entry.event] = next_list
                        end
                        break
                    end
                end
            end
            table.remove(self._listener_owners, i)
        end
    end

    -- 6. Remove owned exact & wildcard interactions
    local owned_interactions = {}
    for cid, i_owner in pairs(self._interaction_owners) do
        if i_owner == owner then
            table.insert(owned_interactions, cid)
        end
    end
    for _, cid in ipairs(owned_interactions) do
        self.interactions[cid] = nil
        self._interaction_owners[cid] = nil
    end
    for i = #self.interaction_patterns, 1, -1 do
        if self.interaction_patterns[i]._owner == owner then
            table.remove(self.interaction_patterns, i)
        end
    end

    -- 7. Remove owned exact & wildcard modals
    local owned_modals = {}
    for cid, m_owner in pairs(self._modal_owners) do
        if m_owner == owner then
            table.insert(owned_modals, cid)
        end
    end
    for _, cid in ipairs(owned_modals) do
        self.modals[cid] = nil
        self._modal_owners[cid] = nil
    end
    for i = #self.modal_patterns, 1, -1 do
        if self.modal_patterns[i]._owner == owner then
            table.remove(self.modal_patterns, i)
        end
    end

    -- 8. Remove owned component views
    for i = #self._component_owners, 1, -1 do
        local entry = self._component_owners[i]
        if entry.owner == owner then
            for j = #self.components, 1, -1 do
                if self.components[j] == entry.view then
                    table.remove(self.components, j)
                    break
                end
            end
            if type(entry.view) == "table" and type(entry.view.stop) == "function" then
                pcall(entry.view.stop, entry.view)
            end
            table.remove(self._component_owners, i)
        end
    end
end

function Bot:add_cog(cog)
    if type(cog) ~= "table" or type(cog.name) ~= "string" or cog.name == "" then
        error("Bot:add_cog requires a cog table with a non-empty string name", 0)
    end
    if self.cogs[cog.name] then
        error("Cog already loaded: " .. cog.name, 0)
    end

    local parent_owner = self:_current_owner()
    local cog_owner = "cog:" .. cog.name
    cog.bot = self
    table.insert(self._owner_stack, cog_owner)

    local ok, err = pcall(function()
        if type(cog.setup) == "function" then
            cog:setup(self)
        end
        if cog._is_declarative then
            cog:_register_declarative(self)
        else
            if type(cog.register_commands) == "function" and not cog._legacy_commands_registered then
                cog:register_commands(self, self.prefix)
            end
            if type(cog.register_listeners) == "function" and not cog._legacy_listeners_registered then
                cog:register_listeners(self)
            end
        end
    end)

    table.remove(self._owner_stack)

    if not ok then
        self:_remove_resources_by_owner(cog_owner)
        cog.bot = nil
        error(err, 0)
    end

    self.cogs[cog.name] = cog
    if parent_owner then
        self._cog_owners[cog.name] = parent_owner
    end
    return cog
end

function Bot:remove_cog(name_or_cog)
    local name = type(name_or_cog) == "table" and name_or_cog.name or name_or_cog
    local cog = name and self.cogs[name] or nil
    if not cog then
        return false
    end

    if type(cog.teardown) == "function" then
        pcall(cog.teardown, cog, self)
    end
    self:_remove_resources_by_owner("cog:" .. name)
    self.cogs[name] = nil
    self._cog_owners[name] = nil
    self._cog_module_paths[name] = nil
    cog.bot = nil
    return true
end

function Bot:reload_cog(name)
    local meta = self._cog_module_paths[name]
    if not meta then
        error("Cog '" .. tostring(name) .. "' was not loaded via load_cogs and cannot be reloaded", 0)
    end

    local prev_cog = self.cogs[name]
    local loaded_key = meta.loaded_key or meta.module_path
    local prev_loaded_mod = package.loaded[meta.module_path]
    local prev_loaded_key = package.loaded[loaded_key]
    package.loaded[meta.module_path] = nil
    package.loaded[loaded_key] = nil

    local function restore_loaded()
        package.loaded[meta.module_path] = prev_loaded_mod
        package.loaded[loaded_key] = prev_loaded_key
    end

    -- Load and validate replacement module BEFORE removing the active cog
    local load_ok, mod, new_loaded_key = pcall(load_cog_module, meta.module_path, meta.file_path, meta.absolute)
    if not load_ok then
        restore_loaded()
        error(mod, 0)
    end
    if not Cog.is_cog(mod) then
        package.loaded[new_loaded_key or meta.module_path] = nil
        restore_loaded()
        error("Reloaded module '" .. meta.file_path .. "' did not return a cog", 0)
    end
    if mod.name ~= name and self.cogs[mod.name] then
        package.loaded[new_loaded_key or meta.module_path] = nil
        restore_loaded()
        error("Cog already loaded: " .. mod.name, 0)
    end

    self:remove_cog(name)

    local ok, err = pcall(self.add_cog, self, mod)
    if not ok then
        package.loaded[new_loaded_key or meta.module_path] = nil
        restore_loaded()
        if prev_cog then
            pcall(self.add_cog, self, prev_cog)
            self._cog_module_paths[name] = meta
        end
        error(err, 0)
    end

    meta.loaded_key = new_loaded_key or meta.module_path
    self._cog_module_paths[mod.name] = meta
    return mod
end

function Bot:load_cogs(dir, _opts)
    if type(dir) ~= "string" or dir == "" then
        error("Bot:load_cogs requires a directory path", 0)
    end

    local entries = list_directory(dir)
    local files = {}
    for _, entry in ipairs(entries) do
        if type(entry) == "string" and entry:sub(1, 1) ~= "_" and entry:sub(-4) == ".lua" then
            table.insert(files, entry)
        end
    end
    table.sort(files)

    local dir_clean = dir:gsub("[/\\]+$", "")
    local absolute = is_absolute_path(dir_clean)
    local rel_module_base = dir_clean:gsub("^%.[/\\]+", ""):gsub("[/\\]+", ".")
    local loaded = {}

    for _, filename in ipairs(files) do
        local stem = filename:sub(1, -5)
        local file_path = dir_clean .. "/" .. filename
        local module_path
        if absolute then
            module_path = dir_clean .. "/" .. stem
        elseif rel_module_base == "" or rel_module_base == "." then
            module_path = stem
        else
            module_path = rel_module_base .. "." .. stem
        end

        local mod, loaded_key = load_cog_module(module_path, file_path, absolute)
        if Cog.is_cog(mod) then
            local add_ok, add_err = pcall(self.add_cog, self, mod)
            if not add_ok then
                package.loaded[module_path] = nil
                if loaded_key then package.loaded[loaded_key] = nil end
                error(add_err, 0)
            end
            self._cog_module_paths[mod.name] = {
                module_path = module_path,
                loaded_key = loaded_key or module_path,
                file_path = file_path,
                absolute = absolute,
            }
            table.insert(loaded, mod.name)
        elseif type(mod) == "table" and type(mod.setup) == "function" then
            package.loaded[module_path] = mod
            self._extension_file_paths[module_path] = {
                file_path = file_path,
                loaded_key = loaded_key or module_path,
                absolute = absolute,
            }
            local ext_ok, ext_err = pcall(self.load_extension, self, module_path)
            if not ext_ok then
                self._extension_file_paths[module_path] = nil
                package.loaded[module_path] = nil
                if loaded_key then package.loaded[loaded_key] = nil end
                error(ext_err, 0)
            end
            table.insert(loaded, module_path)
        else
            package.loaded[module_path] = nil
            if loaded_key then package.loaded[loaded_key] = nil end
            error("Invalid cog or extension module in '" .. file_path .. "': expected discord.cog or { setup = function(bot) ... end }", 0)
        end
    end

    return loaded
end

function Bot:load_extension(name)
    if type(name) ~= "string" or name == "" then
        error("Bot:load_extension requires a module name", 0)
    end
    if self.extensions[name] then
        error("Extension is already loaded: " .. name, 0)
    end

    local ok, extension
    local file_meta = self._extension_file_paths[name]
    if file_meta and not package.loaded[name] then
        ok, extension = pcall(load_cog_module, name, file_meta.file_path, file_meta.absolute)
    else
        ok, extension = pcall(require, name)
    end
    if not ok then
        error("Failed to load extension " .. name .. ": " .. tostring(extension), 0)
    end
    if type(extension) ~= "table" or type(extension.setup) ~= "function" then
        package.loaded[name] = nil
        error("Extension " .. name .. " must return a table with setup(bot)", 0)
    end

    local ext_owner = "extension:" .. name
    table.insert(self._owner_stack, ext_owner)
    local setup_ok, cleanup = pcall(extension.setup, self)
    table.remove(self._owner_stack)

    if not setup_ok then
        self:_remove_resources_by_owner(ext_owner)
        package.loaded[name] = nil
        error("Failed to set up extension " .. name .. ": " .. tostring(cleanup), 0)
    end

    self.extensions[name] = {
        module = extension,
        owner = ext_owner,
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
    self:_remove_resources_by_owner(loaded.owner)
    local ext_meta = self._extension_file_paths[name]
    self.extensions[name] = nil
    package.loaded[name] = nil
    if ext_meta and ext_meta.loaded_key then
        package.loaded[ext_meta.loaded_key] = nil
    end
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
    local owner = self:_current_owner()
    if owner then
        table.insert(self._component_owners, { view = view, owner = owner })
    end
    if type(view) == "table" and type(view.start_timeout) == "function" then
        view:start_timeout()
    end
    return self
end

-- Registers a callback for a specific custom_id, invoked when a component
-- interaction or modal submit with that custom_id is dispatched.
function Bot:add_modal(modal_or_id, callback)
    local owner = self:_current_owner()
    if type(modal_or_id) == "string" and type(callback) == "function" then
        local modal = {
            custom_id = modal_or_id,
            on_submit = callback,
            stopped = false,
        }
        if modal_or_id:find("*", 1, true) then
            upsert_pattern_entry(self.modal_patterns, modal_or_id, { modal = modal, _owner = owner })
        else
            self.modals[modal_or_id] = modal
            self._modal_owners[modal_or_id] = owner
        end
    elseif type(modal_or_id) == "table" and type(modal_or_id.custom_id) == "string" then
        if modal_or_id.custom_id:find("*", 1, true) then
            upsert_pattern_entry(self.modal_patterns, modal_or_id.custom_id, { modal = modal_or_id, _owner = owner })
        else
            self.modals[modal_or_id.custom_id] = modal_or_id
            self._modal_owners[modal_or_id.custom_id] = owner
        end
    end
    return self
end

function Bot:interaction(custom_id, callback)
    local owner = self:_current_owner()
    if type(custom_id) == "string" and custom_id:find("*", 1, true) then
        if callback == nil then
            remove_pattern_entry(self.interaction_patterns, custom_id)
        else
            upsert_pattern_entry(self.interaction_patterns, custom_id, { callback = callback, _owner = owner })
        end
    else
        self.interactions[custom_id] = callback
        if callback == nil then
            self._interaction_owners[custom_id] = nil
        else
            self._interaction_owners[custom_id] = owner
        end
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

    local function bind_client(event_name, fn)
        if self.client._on_sync then
            self.client:_on_sync(event_name, fn)
        else
            self.client:on(event_name, fn)
        end
    end

    -- Keep interaction dispatch on a pooled coroutine so slash/context-menu/
    -- autocomplete callbacks that yield for HTTP never suspend the WS read loop.
    self.client:on("interaction_create", function(interaction)
        self:dispatch_interaction(interaction)
    end)

    bind_client("message_create", function(message)
        self:dispatch_message(message, true)
        self:emit("message_create", message)
    end)

    -- Forward voice gateway events, needed by voice/Lavalink integrations
    -- to build the voiceUpdate payload.
    for _, event_name in ipairs({ "voice_state_update", "voice_server_update" }) do
        bind_client(event_name, function(...)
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
        bind_client(event_name, function(...)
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
function Bot:dispatch_message(message, async)
    local author = message.author
    if author and author.bot then
        return false
    end

    local content = message.content
    if type(content) ~= "string" then
        return false
    end

    local prefix = self.prefix
    local len = #content
    local plen = #prefix
    local start_idx
    local rest

    local matched_default
    if plen == 1 then
        matched_default = len >= 1 and string_byte(content, 1) == string_byte(prefix, 1)
    elseif plen == 0 then
        matched_default = true
    else
        matched_default = len >= plen and string_sub(content, 1, plen) == prefix
    end

    if matched_default then
        if len == plen then
            return false
        end
        start_idx = plen + 1
    else
        if not self._has_custom_prefixes and self._prefix_snapshot == prefix then
            return false
        end
        for cmd_name, custom_prefix in pairs(self.prefixes or {}) do
            if custom_prefix and custom_prefix ~= "" and string_sub(content, 1, #custom_prefix) == custom_prefix then
                local after = string_sub(content, #custom_prefix + 1)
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

    local commands = self.commands
    local name
    if start_idx ~= nil and not self._has_multiword_commands then
        local b = string_byte(content, start_idx)
        if b == 32 or (b >= 9 and b <= 13) then
            return false
        end
        local i = start_idx + 1
        while i <= len do
            local c = string_byte(content, i)
            if c == 32 or (c >= 9 and c <= 13) then
                break
            end
            i = i + 1
        end
        name = string_sub(content, start_idx, i - 1)
    else
        rest = rest or string_sub(content, start_idx)
        local first, second = rest:match("^(%S+)%s+(%S+)")
        if first and second and commands[first .. " " .. second] then
            name = first .. " " .. second
        else
            name = rest:match("^(%S+)")
        end
        if not name then
            return false
        end
    end

    local func = commands[name]
    if not func then
        return false
    end

    local checks = self.command_checks[name]
    local fast_invoke = not self.context_class
        and (not checks or #checks == 0)
        and self.get_context == default_get_context
        and self.run_checks == default_run_checks

    if async then
        if fast_invoke then
            event_dispatch.run1(func, message, function(err)
                self:emit("command_error", message, err)
            end)
        else
            event_dispatch.run0(function()
                invoke_command(self, name, func, message)
            end, function(err)
                self:emit("command_error", message, err)
            end)
        end
        return true
    end

    local ok, err
    if fast_invoke then
        ok, err = pcall(func, message)
    else
        ok, err = pcall(invoke_command, self, name, func, message)
    end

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
