-- lib/interactions/slash.lua
-- Slash command context for application commands
--
-- Public Contract:
--   SlashCommandContext.new(interaction, client, context_class) -> SlashCommandContext
--     context_class: optional table to use as the context's metatable
--     __index instead of M.SlashCommandContext, for custom context
--     subclasses (see Bot:get_application_context). Should set its own
--     __index chain back to M.SlashCommandContext (or a compatible table)
--     to keep the built-in methods (respond/edit/parse_option/etc)
--     available, the same way pycord's ApplicationContext subclasses do
--     via normal Python inheritance.
--
--   SlashCommandContext:author -> User
--     Interaction author. Built from interaction.member.user for guild
--     interactions, interaction.user for DMs (Discord only ever sends one
--     of the two).
--
--   SlashCommandContext:guild -> table or nil
--     Minimal { id = ... } table built from interaction.guild_id, since
--     Discord's interaction payload never includes a full guild object.
--     nil for DMs.
--
--   SlashCommandContext:channel -> Channel
--     Channel.
--
--   SlashCommandContext:message -> Message or nil
--     Message (nil for slash commands).
--
--   SlashCommandContext:args -> table
--     Parsed command arguments.
--
--   SlashCommandContext:options -> table
--     Command options (choices, autocomplete results).
--
--   SlashCommandContext:bot -> Client
--     Client instance.
--
--   SlashCommandContext:reply(message, options) -> Response
--     Reply to the interaction.

local bitwise = require("../core/bitwise")

local M = {}

local function resolve_application_id(self)
    return self.application_id or (self.bot and self.bot.application_id)
end

local function normalize_allowed_mentions(allowed_mentions)
    if type(allowed_mentions) == "table" and type(allowed_mentions.to_dict) == "function" then
        return allowed_mentions:to_dict()
    end
    return allowed_mentions
end

local function normalize_embeds(embeds)
    if type(embeds) ~= "table" then
        return embeds
    end
    local out = {}
    for i, embed in ipairs(embeds) do
        out[i] = (type(embed) == "table" and type(embed.to_dict) == "function") and embed:to_dict() or embed
    end
    return out
end

local function normalize_components(components, view)
    if view and type(view.to_components) == "function" then
        return view:to_components()
    end
    return components
end

-- SlashCommandContext class
M.SlashCommandContext = {
    author = nil,
    guild = nil,
    channel = nil,
    message = nil,
    args = {},
    options = {},
    bot = nil,
}

-- Create a new context
function M.new(interaction, client, context_class)
    -- Discord only ever sends one of interaction.user or
    -- interaction.member.user, never both: interaction.user is set for
    -- DM interactions, interaction.member.user for guild interactions.
    -- Falling back to interaction.user alone left ctx.author nil for
    -- every real guild invocation.
    local author = interaction.user
    if not author and interaction.member then
        author = interaction.member.user
    end

    -- Discord's interaction payload does not include a full guild
    -- object, only interaction.guild_id (a snowflake string), so ctx.guild
    -- is built as a minimal { id = ... } table rather than left as the
    -- always-nil interaction.guild field. nil for DMs, matching the
    -- documented "Guild or nil" contract.
    local guild = nil
    if interaction.guild_id then
        guild = { id = interaction.guild_id }
    end

    local ctx = {
        author = author,
        guild = guild,
        channel = interaction.channel,
        message = interaction.message,
        args = {},
        options = {},
        bot = client,
        application_id = interaction.application_id,
        interaction_id = interaction.id,
        interaction_token = interaction.token,
    }
    setmetatable(ctx, {
        __index = context_class or M.SlashCommandContext
    })

    -- Parse arguments from interaction data
    if interaction.data and interaction.data.options then
        for _, opt in ipairs(interaction.data.options) do
            ctx:parse_option(opt, interaction.data.resolved)
        end
    end

    -- Resolve a context menu command's target (user or message command),
    -- mirrors pycord passing member/message as the second callback argument.
    -- interaction.data.target_id points into interaction.data.resolved.
    local data = interaction.data
    if data and data.target_id and data.resolved then
        local resolved_member = data.resolved.members and data.resolved.members[data.target_id]
        local resolved_user = data.resolved.users and data.resolved.users[data.target_id]
        if resolved_member and resolved_user then
            local merged = {}
            for k, v in pairs(resolved_user) do merged[k] = v end
            for k, v in pairs(resolved_member) do merged[k] = v end
            merged.user = resolved_user
            ctx.target_user = merged
        elseif resolved_member then
            ctx.target_user = resolved_member
        elseif resolved_user then
            ctx.target_user = resolved_user
        end

        if data.resolved.messages and data.resolved.messages[data.target_id] then
            ctx.target_message = data.resolved.messages[data.target_id]
        end
    end

    return ctx
end

-- Parse an option. resolved is interaction.data.resolved, needed to look
-- up the actual User/Channel/Role/Member objects for option types 6-8/10,
-- since Discord only sends their snowflake id as opt.value, never an
-- inline user/channel/role/mentionable field on the option itself.
function M.SlashCommandContext:parse_option(opt, resolved)
    local name = opt.name
    resolved = resolved or {}

    if opt.type == 3 then
        -- String option
        self.args[name] = opt.value
    elseif opt.type == 4 then
        -- Integer option
        self.args[name] = tonumber(opt.value)
    elseif opt.type == 5 then
        -- Boolean option
        self.args[name] = opt.value == true or opt.value == "true"
    elseif opt.type == 6 then
        -- User option: resolved via interaction.data.resolved.users,
        -- opt.value is just the user id.
        local user = resolved.users and resolved.users[opt.value]
        if user then
            self.args[name] = {
                id = user.id,
                discriminator = user.discriminator,
                username = user.username,
                global_name = user.global_name,
            }
        else
            self.args[name] = { id = opt.value }
        end
    elseif opt.type == 7 then
        -- Channel option: resolved via interaction.data.resolved.channels,
        -- opt.value is just the channel id.
        local channel = resolved.channels and resolved.channels[opt.value]
        if channel then
            self.args[name] = {
                id = channel.id,
                type = channel.type,
                name = channel.name,
            }
        else
            self.args[name] = { id = opt.value }
        end
    elseif opt.type == 8 then
        -- Role option: resolved via interaction.data.resolved.roles,
        -- opt.value is just the role id.
        local role = resolved.roles and resolved.roles[opt.value]
        if role then
            self.args[name] = {
                id = role.id,
                name = role.name,
            }
        else
            self.args[name] = { id = opt.value }
        end
    elseif opt.type == 9 then
        local user = resolved.users and resolved.users[opt.value]
        local role = resolved.roles and resolved.roles[opt.value]
        if user then
            self.args[name] = {
                id = user.id,
                type = "user",
                name = user.global_name or user.username,
            }
        elseif role then
            self.args[name] = {
                id = role.id,
                type = "role",
                name = role.name,
            }
        else
            self.args[name] = { id = opt.value }
        end
    elseif opt.type == 10 then
        self.args[name] = tonumber(opt.value)
    elseif opt.type == 11 then
        local attachment = resolved.attachments and resolved.attachments[opt.value]
        self.args[name] = attachment or { id = opt.value }
    elseif opt.type == 1 then
        -- Subcommand
        if opt.options then
            for _, sub in ipairs(opt.options) do
                self:parse_option(sub, resolved)
            end
        end
    elseif opt.type == 2 then
        -- Subcommand group
        if opt.options then
            for _, sub in ipairs(opt.options) do
                self:parse_option(sub, resolved)
            end
        end
    end
end

-- Get an argument with default
function M.SlashCommandContext:get_arg(name, default)
    local value = self.args[name]
    if value ~= nil then
        return value
    end
    return default
end

-- Get an argument or throw error
function M.SlashCommandContext:require_arg(name)
    if self.args[name] ~= nil then
        return self.args[name]
    end
    error("Missing required argument: " .. name, 0)
end

-- Sends the initial response to this interaction, mirrors pycord's
-- ctx.respond(content, ephemeral=False). Must be called within Discord's
-- 3 second interaction window; after that use ctx:edit instead.
function M.SlashCommandContext:respond(content, opts)
    opts = opts or {}
    if not self.bot or not self.bot.rest then
        error("SlashCommandContext has no rest client attached, cannot respond", 0)
    end

    local data = { content = content }
    if opts.flags ~= nil then
        data.flags = opts.flags
    end
    if opts.ephemeral then
        data.flags = bitwise.bor(data.flags or 0, 64)
    end
    if opts.tts ~= nil then
        data.tts = opts.tts
    end
    if opts.embeds then
        data.embeds = normalize_embeds(opts.embeds)
    end
    local components = normalize_components(opts.components, opts.view)
    if components then
        data.components = components
    end
    if opts.poll then
        data.poll = type(opts.poll.to_dict) == "function" and opts.poll:to_dict() or opts.poll
    end
    if opts.allowed_mentions then
        data.allowed_mentions = normalize_allowed_mentions(opts.allowed_mentions)
    end
    if opts.attachments ~= nil then
        data.attachments = opts.attachments
    end

    local files = opts.files
    if files and #files > 0 then
        local Multipart = require("../http/multipart")
        data = Multipart.with_attachments(data, files)
    end
    local payload = {
        type = 4,
        data = data,
    }

    local req_opts = opts.with_response and { with_response = true } or nil
    return self.bot.rest:create_interaction_response(
        self.interaction_id,
        self.interaction_token,
        payload,
        files,
        req_opts
    )
end

-- Alias for respond, for familiarity with Message:reply.
function M.SlashCommandContext:reply(content, opts)
    return self:respond(content, opts)
end

function M.SlashCommandContext:defer(opts)
    opts = opts or {}
    if not self.bot or not self.bot.rest then
        error("SlashCommandContext has no rest client attached, cannot defer", 0)
    end
    local flags = opts.flags
    if opts.ephemeral then
        flags = bitwise.bor(flags or 0, 64)
    end
    local payload = { type = 5 }
    if flags ~= nil then
        payload.data = { flags = flags }
    end
    local req_opts = opts.with_response and { with_response = true } or nil
    return self.bot.rest:create_interaction_response(
        self.interaction_id,
        self.interaction_token,
        payload,
        nil,
        req_opts
    )
end

function M.SlashCommandContext:send_modal(modal)
    if not self.bot or not self.bot.rest then
        error("SlashCommandContext has no rest client attached, cannot send modal", 0)
    end
    local data = modal.to_component and modal:to_component() or modal
    return self.bot.rest:create_interaction_response(
        self.interaction_id,
        self.interaction_token,
        { type = 9, data = data }
    )
end

-- Edits the original interaction response, mirrors pycord's ctx.edit.
function M.SlashCommandContext:edit(content, opts)
    opts = opts or {}
    if not self.bot or not self.bot.rest then
        error("SlashCommandContext has no rest client attached, cannot edit", 0)
    end

    local payload = { content = content }
    if opts.flags ~= nil then
        payload.flags = opts.flags
    end
    if opts.embeds then
        payload.embeds = normalize_embeds(opts.embeds)
    end
    local components = normalize_components(opts.components, opts.view)
    if components then
        payload.components = components
    end
    if opts.allowed_mentions then
        payload.allowed_mentions = normalize_allowed_mentions(opts.allowed_mentions)
    end
    if opts.attachments ~= nil then
        payload.attachments = opts.attachments
    end

    local files = opts.files
    if files and #files > 0 then
        local Multipart = require("../http/multipart")
        payload = Multipart.with_attachments(payload, files)
    end
    return self.bot.rest:edit_interaction_response(
        resolve_application_id(self),
        self.interaction_token,
        payload,
        files
    )
end

local function followup_payload(content, opts)
    local payload = {}
    if type(content) == "table" then
        for key, value in pairs(content) do
            if key ~= "files" then
                payload[key] = value
            end
        end
    else
        payload.content = content
    end
    opts = opts or {}
    if opts.flags ~= nil then
        payload.flags = opts.flags
    end
    if opts.ephemeral then
        payload.flags = bitwise.bor(payload.flags or 0, 64)
    end
    if opts.tts ~= nil then
        payload.tts = opts.tts
    end
    if opts.embeds then
        payload.embeds = normalize_embeds(opts.embeds)
    end
    local components = normalize_components(opts.components, opts.view)
    if components then
        payload.components = components
    end
    if opts.allowed_mentions then
        payload.allowed_mentions = opts.allowed_mentions
    end
    if payload.allowed_mentions then
        payload.allowed_mentions = normalize_allowed_mentions(payload.allowed_mentions)
    end
    if opts.attachments ~= nil then
        payload.attachments = opts.attachments
    end
    local files = opts.files or (type(content) == "table" and content.files)
    if files and #files > 0 then
        local Multipart = require("../http/multipart")
        payload = Multipart.with_attachments(payload, files)
    end
    return payload, files
end

function M.SlashCommandContext:original_response()
    local Message = require("../models/message")
    local data = self.bot.rest:get_original_interaction_response(resolve_application_id(self), self.interaction_token)
    return Message.new(data, self.bot.http)
end

function M.SlashCommandContext:delete_original_response()
    return self.bot.rest:delete_original_interaction_response(resolve_application_id(self), self.interaction_token)
end

function M.SlashCommandContext:send_followup(content, opts)
    local Message = require("../models/message")
    local payload, files = followup_payload(content, opts)
    local data = self.bot.rest:create_followup_message(resolve_application_id(self), self.interaction_token, payload, files)
    return Message.new(data, self.bot.http)
end

function M.SlashCommandContext:fetch_followup(message_id)
    local Message = require("../models/message")
    local data = self.bot.rest:get_followup_message(resolve_application_id(self), self.interaction_token, message_id)
    return Message.new(data, self.bot.http)
end

function M.SlashCommandContext:edit_followup(message_id, content, opts)
    local Message = require("../models/message")
    local payload, files = followup_payload(content, opts)
    local data = self.bot.rest:edit_followup_message(resolve_application_id(self), self.interaction_token, message_id, payload, files)
    return Message.new(data, self.bot.http)
end

function M.SlashCommandContext:delete_followup(message_id)
    return self.bot.rest:delete_followup_message(resolve_application_id(self), self.interaction_token, message_id)
end

return M
