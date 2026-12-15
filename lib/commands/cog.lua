-- lib/commands/cog.lua
-- Cog class for ext.commands (supports both legacy Cog.new and declarative Cog.define / discord.cog)

local permission = require("../models/permission")
local SlashCommandGroup = require("../interactions/slash_command_group")
local tasks = require("../ext/tasks")

local M = {}

M.Cog = {
    commands = {},
    listeners = {},
}

local function merge_checks(base_checks, extra_checks)
    local merged = {}
    for _, check in ipairs(base_checks or {}) do
        merged[#merged + 1] = check
    end
    for _, check in ipairs(extra_checks or {}) do
        merged[#merged + 1] = check
    end
    return merged
end

local function resolve_inherited(def_val, cog_val)
    if def_val == false then
        return nil
    end
    if def_val ~= nil then
        return def_val
    end
    if cog_val == false then
        return nil
    end
    return cog_val
end

local function resolve_default_permissions(def)
    if def.default_member_permissions ~= nil then
        if type(def.default_member_permissions) == "number" then
            return string.format("%.0f", def.default_member_permissions)
        end
        return def.default_member_permissions
    end
    if def.permissions ~= nil then
        return string.format("%.0f", permission.resolve_permission(def.permissions))
    end
    return nil
end

local function prepare_options(options, autocomplete_map)
    if not options then
        return nil
    end
    local copy = {}
    for i, opt in ipairs(options) do
        local item = {}
        for k, v in pairs(opt) do
            item[k] = v
        end
        if autocomplete_map and item.name and autocomplete_map[item.name] and item.autocomplete == nil then
            item.autocomplete = true
        end
        copy[i] = item
    end
    return copy
end

local function attach_autocomplete(cmd, cog, autocomplete_map)
    if type(autocomplete_map) ~= "table" then
        return
    end
    for opt_name, fn in pairs(autocomplete_map) do
        if type(fn) ~= "function" then
            error("Autocomplete handler for option '" .. tostring(opt_name) .. "' must be a function", 0)
        end
        cmd:set_autocomplete(opt_name, function(ctx)
            return fn(cog, ctx)
        end)
    end
end

local function normalize_command_def(cog_name, kind, cmd_name, def)
    if type(def) == "function" then
        return { run = def }
    end
    if type(def) ~= "table" then
        error("Cog '" .. cog_name .. "' " .. kind .. " '" .. tostring(cmd_name) .. "' must be a table or function", 0)
    end
    return def
end

local function build_command_opts(cog, def, is_subcommand)
    local opts = {
        description = def.description,
        options = prepare_options(def.options, def.autocomplete),
        checks = is_subcommand and (def.checks or {}) or merge_checks(cog.checks, def.checks),
        guild_ids = resolve_inherited(def.guild_ids, cog.guild_ids),
        default_member_permissions = resolve_default_permissions(def),
        name_localizations = def.name_localizations,
        description_localizations = def.description_localizations,
        integration_types = resolve_inherited(def.integration_types, cog.integration_types),
        contexts = resolve_inherited(def.contexts, cog.contexts),
        nsfw = def.nsfw,
        handler = def.handler,
    }
    return opts
end

-- Legacy Cog constructor (100% backwards compatible)
function M.new(name)
    local cog = {
        name = name,
        commands = {},
        listeners = {},
    }
    setmetatable(cog, {
        __index = M.Cog,
    })
    return cog
end

-- Declarative Cog constructor (exported as discord.cog)
function M.define(name, spec)
    if type(name) ~= "string" or name == "" then
        error("Cog.define requires a non-empty string name", 0)
    end
    if spec ~= nil and type(spec) ~= "table" then
        error("Cog.define requires a specification table", 0)
    end

    local cog = {}
    for k, v in pairs(spec or {}) do
        cog[k] = v
    end
    cog.name = name
    cog._is_declarative = true
    cog._tasks = {}
    if cog.commands == nil then cog.commands = {} end
    if cog.listeners == nil then cog.listeners = {} end

    setmetatable(cog, {
        __index = M.Cog,
    })
    return cog
end

function M.is_cog(value)
    if type(value) ~= "table" then
        return false
    end
    if value._is_declarative then
        return true
    end
    local mt = getmetatable(value)
    return mt ~= nil and mt.__index == M.Cog
end

-- Registers all declarative definitions on bot (called internally by Bot:add_cog)
function M.Cog:_register_declarative(bot)
    -- 1. Slash commands
    if type(self.slash) == "table" then
        for cmd_name, raw_def in pairs(self.slash) do
            local def = normalize_command_def(self.name, "slash command", cmd_name, raw_def)
            local runner = def.run or def.callback
            if type(runner) ~= "function" then
                error("Cog '" .. self.name .. "' slash command '" .. tostring(cmd_name) .. "' requires a run/callback function", 0)
            end
            local opts = build_command_opts(self, def, false)
            opts.callback = function(ctx)
                return runner(self, ctx)
            end
            local cmd = bot:register_application_command(cmd_name, opts)
            attach_autocomplete(cmd, self, def.autocomplete)
        end
    end

    -- 2. Slash command groups & subgroups
    if type(self.groups) == "table" then
        for group_name, gdef in pairs(self.groups) do
            if type(gdef) ~= "table" then
                error("Cog '" .. self.name .. "' group '" .. tostring(group_name) .. "' must be a table", 0)
            end
            local group_opts = {
                checks = merge_checks(self.checks, gdef.checks),
                guild_ids = resolve_inherited(gdef.guild_ids, self.guild_ids),
                default_member_permissions = resolve_default_permissions(gdef),
                name_localizations = gdef.name_localizations,
                description_localizations = gdef.description_localizations,
                integration_types = resolve_inherited(gdef.integration_types, self.integration_types),
                contexts = resolve_inherited(gdef.contexts, self.contexts),
                nsfw = gdef.nsfw,
                handler = gdef.handler,
            }
            local group = SlashCommandGroup.new(group_name, gdef.description, group_opts)

            for sub_name, raw_sub_def in pairs(gdef.commands or {}) do
                local sub_def = normalize_command_def(self.name, "group '" .. tostring(group_name) .. "' subcommand", sub_name, raw_sub_def)
                local runner = sub_def.run or sub_def.callback
                if type(runner) ~= "function" then
                    error("Cog '" .. self.name .. "' group '" .. tostring(group_name) .. "' subcommand '" .. tostring(sub_name) .. "' requires a run/callback function", 0)
                end
                local sub_opts = build_command_opts(self, sub_def, true)
                local sub_cmd = group:command(sub_name, sub_def.description, function(ctx)
                    return runner(self, ctx)
                end, sub_opts)
                attach_autocomplete(sub_cmd, self, sub_def.autocomplete)
            end

            for sg_name, sg_def in pairs(gdef.subgroups or {}) do
                if type(sg_def) ~= "table" then
                    error("Cog '" .. self.name .. "' subgroup '" .. tostring(sg_name) .. "' must be a table", 0)
                end
                local subgroup = group:create_subgroup(sg_name, sg_def.description, {
                    checks = sg_def.checks,
                    name_localizations = sg_def.name_localizations,
                    description_localizations = sg_def.description_localizations,
                })
                for sub_name, raw_sub_def in pairs(sg_def.commands or {}) do
                    local sub_def = normalize_command_def(self.name, "subgroup '" .. tostring(sg_name) .. "' subcommand", sub_name, raw_sub_def)
                    local runner = sub_def.run or sub_def.callback
                    if type(runner) ~= "function" then
                        error("Cog '" .. self.name .. "' subgroup '" .. tostring(sg_name) .. "' subcommand '" .. tostring(sub_name) .. "' requires a run/callback function", 0)
                    end
                    local sub_opts = build_command_opts(self, sub_def, true)
                    local sub_cmd = subgroup:command(sub_name, sub_def.description, function(ctx)
                        return runner(self, ctx)
                    end, sub_opts)
                    attach_autocomplete(sub_cmd, self, sub_def.autocomplete)
                end
            end

            bot:register_slash_command_group(group)
        end
    end

    -- 3. Prefix commands
    if type(self.commands) == "table" then
        for cmd_name, raw_def in pairs(self.commands) do
            local def = normalize_command_def(self.name, "command", cmd_name, raw_def)
            local runner = def.run or def.callback or def.func
            if type(runner) ~= "function" then
                error("Cog '" .. self.name .. "' command '" .. tostring(cmd_name) .. "' requires a run/callback function", 0)
            end
            bot:register_command(
                cmd_name,
                function(ctx, ...)
                    return runner(self, ctx, ...)
                end,
                def.prefix or bot.prefix,
                def.description or "",
                merge_checks(self.checks, def.checks)
            )
        end
    end

    -- 4. User context menu commands
    if type(self.user_commands) == "table" then
        for cmd_name, raw_def in pairs(self.user_commands) do
            local def = normalize_command_def(self.name, "user command", cmd_name, raw_def)
            local runner = def.run or def.callback
            if type(runner) ~= "function" then
                error("Cog '" .. self.name .. "' user command '" .. tostring(cmd_name) .. "' requires a run/callback function", 0)
            end
            bot:user_command({
                name = cmd_name,
                checks = merge_checks(self.checks, def.checks),
                guild_ids = resolve_inherited(def.guild_ids, self.guild_ids),
                default_member_permissions = resolve_default_permissions(def),
                name_localizations = def.name_localizations,
                integration_types = resolve_inherited(def.integration_types, self.integration_types),
                contexts = resolve_inherited(def.contexts, self.contexts),
                nsfw = def.nsfw,
                callback = function(ctx, target)
                    return runner(self, ctx, target)
                end,
            })
        end
    end

    -- 5. Message context menu commands
    if type(self.message_commands) == "table" then
        for cmd_name, raw_def in pairs(self.message_commands) do
            local def = normalize_command_def(self.name, "message command", cmd_name, raw_def)
            local runner = def.run or def.callback
            if type(runner) ~= "function" then
                error("Cog '" .. self.name .. "' message command '" .. tostring(cmd_name) .. "' requires a run/callback function", 0)
            end
            bot:message_command({
                name = cmd_name,
                checks = merge_checks(self.checks, def.checks),
                guild_ids = resolve_inherited(def.guild_ids, self.guild_ids),
                default_member_permissions = resolve_default_permissions(def),
                name_localizations = def.name_localizations,
                integration_types = resolve_inherited(def.integration_types, self.integration_types),
                contexts = resolve_inherited(def.contexts, self.contexts),
                nsfw = def.nsfw,
                callback = function(ctx, message)
                    return runner(self, ctx, message)
                end,
            })
        end
    end

    -- 6. Event listeners
    if type(self.events) == "table" then
        for event_name, edef in pairs(self.events) do
            local fn = edef
            local once = false
            if type(edef) == "table" then
                fn = edef.run or edef.callback
                once = edef.once == true
            end
            if type(fn) ~= "function" then
                error("Cog '" .. self.name .. "' event '" .. tostring(event_name) .. "' must be a function or { run = fn }", 0)
            end
            if once then
                local fired = false
                local wrapper
                wrapper = function(...)
                    if fired then
                        return
                    end
                    fired = true
                    if bot._remove_listener then
                        bot:_remove_listener(event_name, wrapper)
                    end
                    return fn(self, ...)
                end
                bot:on(event_name, wrapper)
            else
                bot:on(event_name, function(...)
                    return fn(self, ...)
                end)
            end
        end
    end

    -- 7. Component interaction handlers (exact or wildcard)
    if type(self.components) == "table" then
        for pattern, fn in pairs(self.components) do
            if type(fn) ~= "function" then
                error("Cog '" .. self.name .. "' component '" .. tostring(pattern) .. "' must be a function", 0)
            end
            bot:interaction(pattern, function(ctx, ...)
                return fn(self, ctx, ...)
            end)
        end
    end

    -- 8. Modal handlers (exact or wildcard)
    if type(self.modals) == "table" then
        for pattern, fn in pairs(self.modals) do
            if type(fn) ~= "function" then
                error("Cog '" .. self.name .. "' modal '" .. tostring(pattern) .. "' must be a function", 0)
            end
            bot:add_modal(pattern, function(ctx, ...)
                return fn(self, ctx, ...)
            end)
        end
    end

    -- 9. Repeating tasks
    if type(self.tasks) == "table" then
        self._tasks = {}
        for task_name, tdef in pairs(self.tasks) do
            if type(tdef) ~= "table" or type(tdef.run) ~= "function" then
                error("Cog '" .. self.name .. "' task '" .. tostring(task_name) .. "' requires a table with run(self)", 0)
            end
            local loop = tasks.loop(function()
                return tdef.run(self)
            end, {
                seconds = tdef.seconds,
                minutes = tdef.minutes,
                hours = tdef.hours,
                time = tdef.time,
                count = tdef.count,
                reconnect = tdef.reconnect,
                backoff = tdef.backoff,
                max_backoff = tdef.max_backoff,
                retry_exceptions = tdef.retry_exceptions,
            })
            if type(tdef.before_loop) == "function" then
                loop:before_loop(function()
                    return tdef.before_loop(self)
                end)
            end
            if type(tdef.after_loop) == "function" then
                loop:after_loop(function(was_cancelled)
                    return tdef.after_loop(self, was_cancelled)
                end)
            end
            if type(tdef.on_error) == "function" then
                loop:error(function(err)
                    return tdef.on_error(self, err)
                end)
            end
            self._tasks[task_name] = loop
            bot:_track_task(loop)
            if tdef.auto_start ~= false then
                loop:start()
            end
        end
    end
end

-- Legacy: Register commands from cog methods
function M.Cog:register_commands(bot, prefix)
    self._legacy_commands_registered = true
    for method, func in pairs(self) do
        if method:sub(1, 8) == "command_" then
            local command_name = method:sub(9)
            local command_func = func

            if type(command_func) == "table" then
                command_name = command_func.name or command_name
                command_func = command_func.func or func
            end

            bot:register_command(command_name, function(ctx, args)
                return command_func(ctx, args)
            end, prefix)
        end
    end
end

-- Legacy: Register listeners from cog methods
function M.Cog:register_listeners(bot)
    self._legacy_listeners_registered = true
    for method, func in pairs(self) do
        if method:sub(1, 3) == "on_" then
            local event_name = method:sub(4)
            local listener_func = func

            bot:on(event_name, function(...)
                return listener_func(...)
            end)
        end
    end
end

return M
