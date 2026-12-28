-- lib/core/validation.lua
-- Shared validation, UTF-8 length, permission formatting, and entitlement helpers.

local M = {}

local ALLOWED_FILE_TYPE_CATEGORIES = {
    image = true,
    video = true,
    audio = true,
}

--- Counts UTF-8 Unicode code points in a string (Lua 5.1 / LuaJIT safe).
function M.utf8_len(str)
    str = tostring(str)
    local count = 0
    for i = 1, #str do
        local b = string.byte(str, i)
        if b < 0x80 or b >= 0xC0 then
            count = count + 1
        end
    end
    return count
end

--- Validates and normalizes Discord `file_types` arrays (FileUpload & Attachment options).
--- Accepts 1..10 entries: 'image', 'video', 'audio', or dot-prefixed single extensions (e.g. '.pdf').
--- Lowercases entries and deduplicates while preserving order.
function M.normalize_file_types(file_types, label)
    if file_types == nil then
        return nil
    end
    local prefix = label or "file_types"
    if type(file_types) ~= "table" then
        error(prefix .. " file_types must be an array of strings", 0)
    end
    local count, max_index = 0, 0
    for key in pairs(file_types) do
        if type(key) ~= "number" or key < 1 or key ~= math.floor(key) then
            error(prefix .. " file_types must be an array of strings", 0)
        end
        count = count + 1
        if key > max_index then
            max_index = key
        end
    end
    if count ~= max_index then
        error(prefix .. " file_types must not have gaps", 0)
    end
    if count == 0 then
        error(prefix .. " file_types must not be empty", 0)
    end
    if count > 10 then
        error(prefix .. " file_types supports at most 10 entries", 0)
    end

    local out = {}
    local seen = {}
    for i, entry in ipairs(file_types) do
        if type(entry) ~= "string" or entry == "" then
            error("Invalid " .. prefix .. " file_types entry at index " .. tostring(i), 0)
        end
        local normalized = entry:lower()
        local is_valid = ALLOWED_FILE_TYPE_CATEGORIES[normalized] == true
            or (normalized:sub(1, 1) == "." and #normalized >= 2 and normalized:sub(2, 2) ~= "."
                and not normalized:find("%.", 2, true)
                and not normalized:find("[%s%c/\\]"))
        if not is_valid then
            error(
                "Invalid " .. prefix .. " file_types entry at index " .. tostring(i)
                    .. ": expected 'image', 'video', 'audio', or a dot-prefixed extension like '.pdf'",
                0
            )
        end
        if not seen[normalized] then
            seen[normalized] = true
            out[#out + 1] = normalized
        end
    end
    return out
end

--- Formats a permission bitfield (Permissions table, number, or decimal string) as a decimal string.
function M.format_permissions(value)
    if type(value) == "table" and value.value ~= nil then
        value = value.value
    end
    if type(value) == "number" then
        if value == 0 then
            return "0"
        end
        return string.format("%.0f", value)
    end
    return tostring(value)
end

--- Validates a Discord snowflake/resource path ID (non-empty string or finite integer without path chars).
function M.validate_path_id(value, label, required_msg)
    if type(value) == "number" then
        if value ~= value or value == math.huge or value == -math.huge or math.floor(value) ~= value then
            error(label .. " must be a valid finite integer or non-empty string", 0)
        end
    elseif type(value) ~= "string" then
        error(required_msg or (label .. " must be a non-empty string or integer"), 0)
    end
    local str = tostring(value)
    if str == "" or str:find("[/?#%s%c%%\\]") then
        error(label .. " must be a valid non-empty ID", 0)
    end
    return str
end

--- Parses `interaction.entitlements` into typed Entitlement instances with http client attached.
function M.resolve_entitlements(interaction, bot, client)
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

return M
