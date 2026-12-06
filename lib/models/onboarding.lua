local class = require("../core/class")

local PromptOption = class("PromptOption")
function PromptOption.new(data)
    data = data or {}
    local emoji = type(data.emoji) == "table" and data.emoji or nil
    local self = {
        id = data.id,
        title = data.title,
        description = data.description,
        channel_ids = data.channel_ids or {},
        role_ids = data.role_ids or {},
        emoji = data.emoji,
        emoji_id = data.emoji_id or (emoji and emoji.id) or nil,
        emoji_name = data.emoji_name or (emoji and emoji.name) or (type(data.emoji) == "string" and data.emoji or nil),
        emoji_animated = data.emoji_animated ~= nil and data.emoji_animated or (emoji and emoji.animated) or nil,
    }
    setmetatable(self, { __index = PromptOption })
    return self
end

-- Discord's PUT /guilds/{guild.id}/onboarding requires flat emoji_id,
-- emoji_name, and emoji_animated fields on prompt options (not nested emoji).
function PromptOption:to_dict()
    local dict = {
        id = self.id,
        title = self.title,
        description = self.description,
        channel_ids = self.channel_ids,
        role_ids = self.role_ids,
    }
    local emoji = type(self.emoji) == "table" and self.emoji or nil
    local emoji_id = self.emoji_id or (emoji and emoji.id)
    local emoji_name = self.emoji_name or (emoji and emoji.name) or (type(self.emoji) == "string" and self.emoji or nil)
    local emoji_animated = self.emoji_animated
    if emoji_animated == nil and emoji then
        emoji_animated = emoji.animated
    end
    if emoji_id ~= nil then dict.emoji_id = emoji_id end
    if emoji_name ~= nil then dict.emoji_name = emoji_name end
    if emoji_animated ~= nil then dict.emoji_animated = emoji_animated end
    return dict
end

local OnboardingPrompt = class("OnboardingPrompt")
function OnboardingPrompt.new(data)
    data = data or {}
    local self = {
        id = data.id,
        type = data.type,
        title = data.title,
        single_select = data.single_select or false,
        required = data.required or false,
        in_onboarding = data.in_onboarding or false,
        options = {},
    }
    setmetatable(self, { __index = OnboardingPrompt })
    for index, option in ipairs(data.options or {}) do self.options[index] = PromptOption.new(option) end
    return self
end

function OnboardingPrompt:to_dict()
    local options = {}
    for index, option in ipairs(self.options) do options[index] = option:to_dict() end
    return {
        id = self.id,
        type = self.type,
        title = self.title,
        single_select = self.single_select,
        required = self.required,
        in_onboarding = self.in_onboarding,
        options = options,
    }
end

local Onboarding = class("Onboarding")
function Onboarding.new(data, guild, http)
    data = data or {}
    local self = {
        guild = guild,
        guild_id = data.guild_id or (guild and guild.id),
        enabled = data.enabled or false,
        mode = data.mode,
        default_channel_ids = data.default_channel_ids or {},
        prompts = {},
        http = http or (guild and guild.http),
    }
    setmetatable(self, { __index = Onboarding })
    for index, prompt in ipairs(data.prompts or {}) do self.prompts[index] = OnboardingPrompt.new(prompt) end
    return self
end

-- PUT /guilds/{guild.id}/onboarding requires prompts, default_channel_ids,
-- enabled, and mode; fall back to existing values when omitted in opts.
function Onboarding:edit(opts)
    if not self.http then error("Onboarding has no http client attached, cannot edit", 0) end
    opts = opts or {}
    local source_prompts = opts.prompts ~= nil and opts.prompts or self.prompts
    local serialized_prompts = {}
    for index, prompt in ipairs(source_prompts or {}) do
        serialized_prompts[index] = type(prompt.to_dict) == "function" and prompt:to_dict() or prompt
    end
    local enabled = self.enabled
    if opts.enabled ~= nil then
        enabled = opts.enabled
    end
    local payload = {
        prompts = serialized_prompts,
        default_channel_ids = opts.default_channel_ids ~= nil and opts.default_channel_ids or self.default_channel_ids,
        enabled = enabled,
        mode = opts.mode ~= nil and opts.mode or (self.mode ~= nil and self.mode or 0),
    }
    local Route = require("../http/route")
    return Onboarding.new(Route.new(self.http):edit_onboarding(self.guild_id, payload, opts.reason), self.guild, self.http)
end

return { Onboarding = Onboarding, OnboardingPrompt = OnboardingPrompt, PromptOption = PromptOption }
