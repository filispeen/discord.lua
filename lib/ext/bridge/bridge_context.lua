-- lib/ext/bridge/bridge_context.lua
-- BridgeContext: a unified context for commands registered through
-- Bot:bridge_command(), contract mirrors pycord discord.ext.bridge.BridgeContext.
--
-- Public Contract:
--   BridgeContext.new(source, kind) -> ctx
--     source: either the raw prefix Message (kind = "prefix") or a
--       SlashCommandContext (kind = "app")
--     kind: "prefix" or "app"
--
--   ctx.is_app -> boolean
--     True when this invocation came from a slash command.
--
--   ctx.author -> User
--   ctx.guild -> Guild or nil
--   ctx.channel -> Channel or nil
--   ctx.bot -> Client
--     Same shape regardless of invocation source.
--
--   ctx:respond(content, opts) -> result
--     Sends the command's reply. On the app path this is the interaction
--     response (or an edit, if a response was already sent, matching
--     pycord's ctx.respond auto-editing after the first call). On the
--     prefix path this is Message:reply.
--
--   ctx:defer() -> result
--     App path: acknowledges the interaction (DEFERRED_CHANNEL_MESSAGE_WITH_SOURCE).
--     Prefix path: a no-op, since prefix commands have no ack window.
--
--   ctx.followup -> table with :send(content, opts)
--     App path: sends a followup message via the webhook endpoint.
--     Prefix path: :send falls back to Message:reply, mirrors ctx.author:send
--     used in the bridge_commands.py example as the non-app equivalent.

local class = require("../../core/class")

local BridgeContext = class("BridgeContext")

function BridgeContext.new(source, kind)
    local self = setmetatable({}, BridgeContext)

    self._source = source
    self.is_app = (kind == "app")
    self._responded = false

    if self.is_app then
        self.author = source.author
        self.guild = source.guild
        self.channel = source.channel
        self.bot = source.bot
        self.args = source.args
    else
        self.author = source.author
        self.guild = source.guild
        self.channel = source.channel
        self.bot = source.bot
        self.args = {}
        if type(source.content) == "string" then
            local parts = {}
            for token in source.content:gmatch("%S+") do
                parts[#parts + 1] = token
            end
            for i = 2, #parts do
                self.args[#self.args + 1] = parts[i]
            end
        end
    end

    self.followup = {
        send = function(_self_followup, content, opts)
            return self:_followup_send(content, opts)
        end,
    }

    return self
end

function BridgeContext:respond(content, opts)
    if self.is_app then
        if self._responded then
            return self._source:edit(content, opts)
        end
        self._responded = true
        return self._source:respond(content, opts)
    end

    self._responded = true
    return self._source:reply(content, opts)
end

-- Alias, mirrors pycord's ctx.reply / ctx.respond overlap on ApplicationContext.
function BridgeContext:reply(content, opts)
    return self:respond(content, opts)
end

function BridgeContext:defer(opts)
    if not self.is_app then
        return nil
    end
    if not self.bot or not self.bot.rest then
        error("BridgeContext has no rest client attached, cannot defer", 0)
    end

    opts = opts or {}
    local bitwise = require("../../core/bitwise")
    local flags = opts.flags
    if opts.ephemeral then
        flags = bitwise.bor(flags or 0, 64)
    end
    local payload = { type = 5 }
    if flags ~= nil then
        payload.data = { flags = flags }
    end

    self._responded = true
    return self.bot.rest:create_interaction_response(
        self._source.interaction_id,
        self._source.interaction_token,
        payload
    )
end

function BridgeContext:_followup_send(content, opts)
    if self.is_app then
        if not self.bot or not self.bot.rest then
            error("BridgeContext has no rest client attached, cannot send a followup", 0)
        end

        opts = opts or {}
        local bitwise = require("../../core/bitwise")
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
        if opts.flags ~= nil then
            payload.flags = opts.flags
        end
        if opts.ephemeral then
            payload.flags = bitwise.bor(payload.flags or 0, 64)
        end
        if opts.embeds then
            payload.embeds = opts.embeds
        end
        if opts.components then
            payload.components = opts.components
        end
        if opts.allowed_mentions then
            payload.allowed_mentions = type(opts.allowed_mentions) == "table"
                and type(opts.allowed_mentions.to_dict) == "function"
                and opts.allowed_mentions:to_dict()
                or opts.allowed_mentions
        end

        local files = opts.files or (type(content) == "table" and content.files)
        if files and #files > 0 then
            local Multipart = require("../../http/multipart")
            payload = Multipart.with_attachments(payload, files)
        end

        local application_id = self._source.application_id or self.bot.application_id
        return self.bot.rest:create_followup_message(
            application_id,
            self._source.interaction_token,
            payload,
            files
        )
    end

    return self._source:reply(content, opts)
end

return BridgeContext
