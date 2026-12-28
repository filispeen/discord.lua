-- lib/interactions/component_context.lua
-- Response helper for MESSAGE_COMPONENT interactions (buttons, selects).
-- Mirrors the parts of pycord's discord.Interaction used by component
-- callbacks: responding with a new message, updating the message the
-- component is attached to, or deferring.
--
-- Public Contract:
--   ComponentContext.new(interaction, bot_or_client) -> ComponentContext
--     Wraps a raw MESSAGE_COMPONENT interaction payload. All fields from
--     the raw interaction (message, member, guild_id, etc) are copied
--     onto the context. custom_id, component_type and values are hoisted
--     from interaction.data onto the context's top level (ctx.custom_id,
--     not ctx.data.custom_id), since Discord always nests them there and
--     never sends them on the interaction's own top level.
--
--   ComponentContext:respond(content, opts) -> Response
--     Sends a new message in response to the interaction (type 4).
--
--   ComponentContext:update(content, opts) -> Response
--     Edits the message the component is attached to (type 7,
--     UPDATE_MESSAGE), mirrors pycord's ctx.response.edit_message.
--
--   ComponentContext:defer(opts) -> Response
--     Acknowledges the interaction without a visible response yet
--     (type 6, DEFERRED_UPDATE_MESSAGE unless opts.with_message is set,
--     which uses type 5, DEFERRED_CHANNEL_MESSAGE_WITH_SOURCE).
--
--   ComponentContext:reply(content, opts) -> Response
--     State-aware reply matching SlashCommandContext:reply.

local class = require("../core/class")
local bitwise = require("../core/bitwise")
local json = require("../core/json_compat")
local validation = require("../core/validation")
local permission = require("../models/permission")

local ComponentContext = class("ComponentContext")

local function resolve_bot_and_client(bot_or_client)
    if type(bot_or_client) ~= "table" then
        return bot_or_client, nil
    end
    if rawget(bot_or_client, "client") ~= nil or type(bot_or_client.dispatch_interaction) == "function" then
        return bot_or_client, rawget(bot_or_client, "client")
    end
    return bot_or_client, bot_or_client
end

local function resolve_rest(self)
    return (self.bot and self.bot.rest) or (self.client and self.client.rest)
end

local function resolve_application_id(self)
    return self.application_id
        or (self.client and self.client.application_id)
        or (self.bot and self.bot.application_id)
end

local function collect_component_values(components, into, resolved, attachments_by_id)
    local resolved_attachments = resolved and resolved.attachments or nil
    for _, comp in ipairs(components or {}) do
        if comp.custom_id then
            if comp.value ~= nil and comp.value ~= json.null then
                into[comp.custom_id] = comp.value
            elseif comp.values ~= nil then
                into[comp.custom_id] = comp.values
                if comp.type == 19 and attachments_by_id and type(comp.values) == "table" then
                    local list = {}
                    for i, att_id in ipairs(comp.values) do
                        list[i] = (resolved_attachments and resolved_attachments[att_id]) or { id = att_id }
                    end
                    attachments_by_id[comp.custom_id] = list
                end
            elseif comp.checked ~= nil then
                into[comp.custom_id] = comp.checked
            end
        end
        if comp.component then
            collect_component_values({ comp.component }, into, resolved, attachments_by_id)
        end
        if comp.components then
            collect_component_values(comp.components, into, resolved, attachments_by_id)
        end
    end
end

function ComponentContext.new(interaction, bot_or_client)
    local self = {}
    for key, value in pairs(interaction) do
        self[key] = value
    end
    setmetatable(self, { __index = ComponentContext })

    local bot, client = resolve_bot_and_client(bot_or_client)

    self.interaction = interaction
    self.bot = bot
    self.client = client
    self.author = interaction.user or (interaction.member and interaction.member.user) or nil
    self.member = interaction.member
    self.member_permissions = interaction.member and interaction.member.permissions or nil
    if self.guild == nil and interaction.guild_id then
        self.guild = { id = interaction.guild_id }
    end
    self.entitlements = validation.resolve_entitlements(interaction, bot, client)
    self.interaction_id = interaction.id
    self.interaction_token = interaction.token
    self._response_state = "initial"
    self._deferred_ephemeral = false

    -- Discord nests custom_id and component_type inside interaction.data,
    -- never on the interaction's top level; hoist them here so callback
    -- code can read ctx.custom_id directly, matching the doc comment
    -- above and every example's usage.
    self.values_by_id = {}
    self.attachments_by_id = {}
    self.resolved = interaction.data and interaction.data.resolved or nil
    if interaction.data then
        self.custom_id = interaction.data.custom_id
        self.component_type = interaction.data.component_type
        self.values = interaction.data.values
        if interaction.data.components then
            collect_component_values(
                interaction.data.components,
                self.values_by_id,
                self.resolved,
                self.attachments_by_id
            )
        end
    end

    return self
end

function ComponentContext:get_attachments(custom_id)
    return self.attachments_by_id[custom_id] or {}
end

function ComponentContext:has_permissions(perm)
    return permission.check_permissions(self.member_permissions, perm)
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

local function build_message_data(content, opts)
    opts = opts or {}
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
        if opts.view and type(opts.view.has_v2) == "function" and opts.view:has_v2() then
            data.flags = bitwise.bor(data.flags or 0, 32768)
        end
    end
    if opts.allowed_mentions then
        data.allowed_mentions = normalize_allowed_mentions(opts.allowed_mentions)
    end
    if opts.attachments ~= nil then
        data.attachments = opts.attachments
    end
    if opts.files and #opts.files > 0 then
        local Multipart = require("../http/multipart")
        data = Multipart.with_attachments(data, opts.files)
    end
    return data
end

function ComponentContext:respond(content, opts)
    local rest = resolve_rest(self)
    if not rest then
        error("ComponentContext has no rest client attached, cannot respond", 0)
    end

    opts = opts or {}
    local payload = {
        type = 4, -- CHANNEL_MESSAGE_WITH_SOURCE
        data = build_message_data(content, opts),
    }

    local res = rest:create_interaction_response(
        self.interaction_id,
        self.interaction_token,
        payload,
        opts.files
    )
    self._response_state = "responded"
    return res
end

function ComponentContext:update(content, opts)
    local rest = resolve_rest(self)
    if not rest then
        error("ComponentContext has no rest client attached, cannot update", 0)
    end

    opts = opts or {}
    local payload = {
        type = 7, -- UPDATE_MESSAGE
        data = build_message_data(content, opts),
    }

    local res = rest:create_interaction_response(
        self.interaction_id,
        self.interaction_token,
        payload,
        opts.files
    )
    self._response_state = "responded"
    return res
end

function ComponentContext:defer(opts)
    opts = opts or {}
    local rest = resolve_rest(self)
    if not rest then
        error("ComponentContext has no rest client attached, cannot defer", 0)
    end

    local response_type = 6 -- DEFERRED_UPDATE_MESSAGE
    local data
    local flags = nil
    if opts.with_message then
        response_type = 5 -- DEFERRED_CHANNEL_MESSAGE_WITH_SOURCE
        flags = opts.flags
        if opts.ephemeral then
            flags = bitwise.bor(flags or 0, 64)
        end
        if flags ~= nil then
            data = { flags = flags }
        end
    end

    local res = rest:create_interaction_response(
        self.interaction_id,
        self.interaction_token,
        { type = response_type, data = data }
    )
    self._response_state = opts.with_message and "deferred" or "deferred_update"
    self._deferred_ephemeral = opts.with_message == true and flags ~= nil and bitwise.band(flags, 64) == 64
    return res
end

function ComponentContext:reply(content, opts)
    if self._response_state == "initial" then
        return self:respond(content, opts)
    end
    if self._response_state == "deferred" then
        if self._deferred_ephemeral and opts and opts.ephemeral == false then
            local res = self:send_followup(content, opts)
            self._response_state = "responded"
            return res
        end
        local res = self:edit(content, opts)
        self._response_state = "responded"
        return res
    end
    if self._response_state == "deferred_update" then
        local res = self:send_followup(content, opts)
        self._response_state = "responded"
        return res
    end
    return self:send_followup(content, opts)
end

function ComponentContext:edit(content, opts)
    local rest = resolve_rest(self)
    if not rest then
        error("ComponentContext has no rest client attached, cannot edit", 0)
    end
    opts = opts or {}
    local payload = build_message_data(content, opts)
    local res = rest:edit_interaction_response(
        resolve_application_id(self),
        self.interaction_token,
        payload,
        opts.files
    )
    if self._response_state == "deferred" or self._response_state == "deferred_update" then
        self._response_state = "responded"
    end
    return res
end

function ComponentContext:send_followup(content, opts)
    local rest = resolve_rest(self)
    if not rest then
        error("ComponentContext has no rest client attached, cannot send followup", 0)
    end
    opts = opts or {}
    local payload = build_message_data(content, opts)
    return rest:create_followup_message(
        resolve_application_id(self),
        self.interaction_token,
        payload,
        opts.files
    )
end

function ComponentContext:send_modal(modal)
    local rest = resolve_rest(self)
    if not rest then
        error("ComponentContext has no rest client attached, cannot send modal", 0)
    end
    local data = modal.to_component and modal:to_component() or modal
    local res = rest:create_interaction_response(
        self.interaction_id,
        self.interaction_token,
        { type = 9, data = data }
    )
    self._response_state = "responded"
    return res
end

return ComponentContext
