-- lib/interactions/option.lua
-- Ergonomic builders for Discord Application Command Option tables.

local enums = require("../core/enums")

local M = {}

local function normalize_choices(choices)
    if choices == nil then
        return nil
    end
    if type(choices) ~= "table" then
        error("option choices must be a table", 0)
    end
    local out = {}
    for i, item in ipairs(choices) do
        local item_type = type(item)
        if item_type == "string" or item_type == "number" then
            out[i] = { name = tostring(item), value = item }
        elseif item_type == "table" and item.name ~= nil then
            local value = item.value
            if value == nil then
                value = item.name
            end
            out[i] = {
                name = tostring(item.name),
                value = value,
            }
            if item.name_localizations ~= nil then
                out[i].name_localizations = item.name_localizations
            end
        else
            error("Invalid option choice at index " .. tostring(i), 0)
        end
    end
    return out
end

local ALLOWED_FILE_TYPE_CATEGORIES = {
    image = true,
    video = true,
    audio = true,
}

local function normalize_file_types(file_types, kind_name, option_type)
    if file_types == nil then
        return nil
    end
    if option_type ~= enums.OPTION_TYPE.ATTACHMENT then
        error("option." .. kind_name .. " does not support file_types (only attachment options do)", 0)
    end
    if type(file_types) ~= "table" then
        error("option." .. kind_name .. " file_types must be an array of strings", 0)
    end
    local count, max_index = 0, 0
    for key in pairs(file_types) do
        if type(key) ~= "number" or key < 1 or key ~= math.floor(key) then
            error("option." .. kind_name .. " file_types must be an array of strings", 0)
        end
        count = count + 1
        if key > max_index then
            max_index = key
        end
    end
    if count ~= max_index then
        error("option." .. kind_name .. " file_types must not have gaps", 0)
    end
    if count == 0 then
        error("option." .. kind_name .. " file_types must not be empty", 0)
    end
    if count > 10 then
        error("option." .. kind_name .. " file_types supports at most 10 entries", 0)
    end
    local out = {}
    for i, entry in ipairs(file_types) do
        if type(entry) ~= "string" or entry == "" then
            error("Invalid file_types entry at index " .. tostring(i), 0)
        end
        local is_valid = ALLOWED_FILE_TYPE_CATEGORIES[entry] == true
            or (entry:sub(1, 1) == "." and #entry >= 2 and entry:sub(2, 2) ~= "."
                and not entry:find("%s") and not entry:find("[/\\]"))
        if not is_valid then
            error(
                "Invalid file_types entry at index " .. tostring(i)
                    .. ": expected 'image', 'video', 'audio', or a dot-prefixed extension like '.pdf'",
                0
            )
        end
        out[i] = entry
    end
    return out
end

local function build_option(kind_name, option_type, name, description, opts)
    if type(name) ~= "string" or name == "" then
        error("option." .. kind_name .. " requires a non-empty string name", 0)
    end
    if type(description) ~= "string" or description == "" then
        error("option." .. kind_name .. " requires a non-empty string description", 0)
    end
    if opts ~= nil and type(opts) ~= "table" then
        error("option." .. kind_name .. " opts must be a table", 0)
    end

    opts = opts or {}
    if opts.choices ~= nil and opts.autocomplete == true then
        error("option." .. kind_name .. " cannot combine choices with autocomplete = true", 0)
    end

    local option = {
        name = name,
        description = description,
        type = option_type,
    }

    if opts.required ~= nil then option.required = opts.required end
    if opts.autocomplete ~= nil then option.autocomplete = opts.autocomplete end
    if opts.choices ~= nil then option.choices = normalize_choices(opts.choices) end

    if option_type == enums.OPTION_TYPE.STRING then
        local min_len = opts.min_length
        if min_len == nil then min_len = opts.min end
        if min_len ~= nil then option.min_length = min_len end

        local max_len = opts.max_length
        if max_len == nil then max_len = opts.max end
        if max_len ~= nil then option.max_length = max_len end
    else
        local min_value = opts.min_value
        if min_value == nil then min_value = opts.min end
        if min_value ~= nil then option.min_value = min_value end

        local max_value = opts.max_value
        if max_value == nil then max_value = opts.max end
        if max_value ~= nil then option.max_value = max_value end

        if opts.min_length ~= nil then option.min_length = opts.min_length end
        if opts.max_length ~= nil then option.max_length = opts.max_length end
    end

    if opts.channel_types ~= nil then option.channel_types = opts.channel_types end
    if opts.file_types ~= nil then
        option.file_types = normalize_file_types(opts.file_types, kind_name, option_type)
    end
    if opts.name_localizations ~= nil then option.name_localizations = opts.name_localizations end
    if opts.description_localizations ~= nil then option.description_localizations = opts.description_localizations end

    return option
end

function M.string(name, description, opts)
    return build_option("string", enums.OPTION_TYPE.STRING, name, description, opts)
end

function M.int(name, description, opts)
    return build_option("int", enums.OPTION_TYPE.INTEGER, name, description, opts)
end

M.integer = M.int

function M.number(name, description, opts)
    return build_option("number", enums.OPTION_TYPE.NUMBER, name, description, opts)
end

function M.bool(name, description, opts)
    return build_option("bool", enums.OPTION_TYPE.BOOLEAN, name, description, opts)
end

M.boolean = M.bool

function M.user(name, description, opts)
    return build_option("user", enums.OPTION_TYPE.USER, name, description, opts)
end

function M.channel(name, description, opts)
    return build_option("channel", enums.OPTION_TYPE.CHANNEL, name, description, opts)
end

function M.role(name, description, opts)
    return build_option("role", enums.OPTION_TYPE.ROLE, name, description, opts)
end

function M.mentionable(name, description, opts)
    return build_option("mentionable", enums.OPTION_TYPE.MENTIONABLE, name, description, opts)
end

function M.attachment(name, description, opts)
    return build_option("attachment", enums.OPTION_TYPE.ATTACHMENT, name, description, opts)
end

return M
