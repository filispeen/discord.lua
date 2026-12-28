-- lib/interactions/autocomplete_context.lua
-- Autocomplete context, contract mirrors pycord discord.AutocompleteContext.
--
-- Public Contract:
--   AutocompleteContext.new(interaction, bot_or_client, focused_name, command) -> ctx
--     interaction: raw APPLICATION_COMMAND_AUTOCOMPLETE interaction payload
--     bot_or_client: Bot or Client instance (available as ctx.bot / ctx.client)
--     focused_name: string, the name of the option currently being typed
--
--   ctx.value -> string or number or nil
--     The partial value currently typed into the focused option.
--
--   ctx.options -> table
--     name -> value for every option already provided in this interaction,
--     including the focused one, so a later option's autocomplete callback
--     can branch on an earlier option's choice (see pycord's
--     ac_example / get_animals pattern keyed off ctx.options["color"]).
--
--   ctx.command -> ApplicationCommand or nil
--     The command this autocomplete interaction belongs to, if resolvable.
--
--   ctx.interaction -> table
--     The raw interaction payload.
--
--   ctx.bot -> Bot or Client
--     The Bot instance (or Client when constructed directly with a Client).
--
--   ctx.client -> Client or nil
--     The underlying Client instance.

local class = require("../core/class")

local AutocompleteContext = class("AutocompleteContext")

local function resolve_bot_and_client(bot_or_client)
    if type(bot_or_client) ~= "table" then
        return bot_or_client, nil
    end
    if rawget(bot_or_client, "client") ~= nil or type(bot_or_client.dispatch_interaction) == "function" then
        return bot_or_client, rawget(bot_or_client, "client")
    end
    return bot_or_client, bot_or_client
end

-- Flattens interaction.data.options into a plain name -> value table,
-- recursing into subcommand/subcommand group option nodes (types 1 and 2)
-- the same way SlashCommandContext:parse_option does.
local function flatten_options(options, into)
    for _, opt in ipairs(options or {}) do
        if opt.type == 1 or opt.type == 2 then
            if opt.options then
                flatten_options(opt.options, into)
            end
        else
            into[opt.name] = opt.value
        end
    end
    return into
end

local function resolve_entitlements(interaction, bot, client)
    local raw = interaction and interaction.entitlements
    local entitlements = {}
    if type(raw) ~= "table" or #raw == 0 then
        return entitlements
    end
    local Entitlement = require("../models/monetization").Entitlement
    local rest = (bot and bot.rest) or (client and client.rest)
    local http_client = (client and client.http) or (bot and bot.http) or (rest and rest.http) or nil
    for i, item in ipairs(raw) do
        entitlements[i] = Entitlement.new(item, http_client)
    end
    return entitlements
end

function AutocompleteContext.new(interaction, bot_or_client, focused_name, command)
    local self = setmetatable({}, AutocompleteContext)
    local bot, client = resolve_bot_and_client(bot_or_client)

    self.interaction = interaction
    self.bot = bot
    self.client = client
    self.command = command
    self.entitlements = resolve_entitlements(interaction, bot, client)

    local data = interaction and interaction.data or {}
    self.options = flatten_options(data.options, {})
    self.value = self.options[focused_name]

    self._responded = false
    return self
end

function AutocompleteContext:respond(choices)
    local rest = (self.bot and self.bot.rest) or (self.client and self.client.rest)
    if not rest then
        error("AutocompleteContext has no rest client attached, cannot respond", 0)
    end
    local formatted = {}
    for i, choice in ipairs(choices or {}) do
        if type(choice) == "table" and choice.name ~= nil then
            formatted[i] = {
                name = tostring(choice.name),
                value = choice.value ~= nil and choice.value or choice.name,
            }
        else
            formatted[i] = { name = tostring(choice), value = choice }
        end
    end
    self._responded = true
    return rest:create_interaction_response(
        self.interaction.id,
        self.interaction.token,
        {
            type = 8,
            data = { choices = formatted },
        }
    )
end

return AutocompleteContext
