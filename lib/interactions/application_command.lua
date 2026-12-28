-- lib/interactions/application_command.lua
-- Application command model and Discord API v10 serializer.

local class = require("../core/class")

local ApplicationCommand = class("ApplicationCommand")

local function validate_options(options)
    if options == nil then return {} end
    if type(options) ~= "table" then
        error("ApplicationCommand options must be an array of option tables", 0)
    end
    local count, max_index = 0, 0
    for key in pairs(options) do
        if type(key) ~= "number" or key < 1 or key ~= math.floor(key) then
            error("ApplicationCommand options must be an array: { { name = ..., type = ... } }", 0)
        end
        count, max_index = count + 1, math.max(max_index, key)
    end
    if count ~= max_index then error("ApplicationCommand options must not have gaps", 0) end
    for index, option in ipairs(options) do
        if type(option) ~= "table" or type(option.name) ~= "string" or option.name == ""
            or type(option.type) ~= "number" then
            error("ApplicationCommand option #" .. index .. " requires string name and numeric type", 0)
        end
    end
    return options
end

local option_fields = {
    "type", "name", "name_localizations", "description", "description_localizations",
    "required", "choices", "autocomplete", "channel_types", "file_types", "min_value",
    "max_value", "min_length", "max_length",
}

local function option_to_dict(option)
    local result = {}
    for _, field in ipairs(option_fields) do
        if option[field] ~= nil then result[field] = option[field] end
    end
    if option.options then
        result.options = {}
        for index, child in ipairs(option.options) do result.options[index] = option_to_dict(child) end
    end
    return result
end

local function format_permissions(value)
    if type(value) == "table" and value.value ~= nil then
        value = value.value
    end
    if type(value) == "number" then
        if value == 0 then return "0" end
        return string.format("%.0f", value)
    end
    return tostring(value)
end

ApplicationCommand.TYPE_CHAT_INPUT = 1
ApplicationCommand.TYPE_USER = 2
ApplicationCommand.TYPE_MESSAGE = 3

function ApplicationCommand.new(name, description, options)
    local self = setmetatable({}, { __index = ApplicationCommand })
    self.id = ""
    self.name = name
    self.description = description
    self.options = validate_options(options)
    self.aliases = {}
    self.type = ApplicationCommand.TYPE_CHAT_INPUT
    self.guild_ids = nil
    self.autocomplete_callbacks = {}
    self.callback = nil
    return self
end

function ApplicationCommand.from_dict(data)
    local self = ApplicationCommand.new(data.name, data.description, data.options)
    for _, field in ipairs({
        "id", "application_id", "guild_id", "type", "name_localizations",
        "description_localizations", "default_member_permissions", "integration_types",
        "contexts", "nsfw", "handler", "version",
    }) do
        self[field] = data[field]
    end
    if data.guild_id then self.guild_ids = { data.guild_id } end
    return self
end

function ApplicationCommand:set_autocomplete(option_name, callback)
    self.autocomplete_callbacks[option_name] = callback
    return self
end

function ApplicationCommand:to_dict()
    local is_chat_input = (self.type or ApplicationCommand.TYPE_CHAT_INPUT) == ApplicationCommand.TYPE_CHAT_INPUT
    local dict = { name = self.name, type = self.type }
    if is_chat_input then
        dict.description = self.description
        if self.options and #self.options > 0 then
            dict.options = {}
            for index, option in ipairs(self.options) do
                dict.options[index] = option_to_dict(option)
                if self.autocomplete_callbacks[option.name] then dict.options[index].autocomplete = true end
            end
        end
        if self.description_localizations ~= nil then
            dict.description_localizations = self.description_localizations
        end
    end
    for _, field in ipairs({
        "name_localizations", "integration_types", "contexts",
        "nsfw", "handler",
    }) do
        if self[field] ~= nil then dict[field] = self[field] end
    end
    if self.default_member_permissions ~= nil then
        dict.default_member_permissions = format_permissions(self.default_member_permissions)
    end
    return dict
end

function ApplicationCommand:add_alias(alias)
    table.insert(self.aliases, alias)
    return self
end

function ApplicationCommand:get_all_names()
    local names = { self.name }
    for _, alias in ipairs(self.aliases) do table.insert(names, alias) end
    return names
end

function ApplicationCommand:matches(input)
    for _, name in ipairs(self:get_all_names()) do
        if input:lower():find(name:lower(), 1, true) then return true end
    end
    return false
end

function ApplicationCommand:exact_match(input)
    input = input:lower()
    for _, name in ipairs(self:get_all_names()) do
        if name:lower() == input then return true end
    end
    return false
end

function ApplicationCommand.get_response_type(_self)
    return "APPLICATION_COMMAND_RESPONSE"
end

return ApplicationCommand
