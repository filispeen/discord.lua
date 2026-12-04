local json = require("../core/json_compat")

local Multipart = {}

local counter = 0

local function boundary()
    counter = counter + 1
    return "discordlua" .. tostring(os.time()) .. tostring(counter)
end

local function escape_header_param(value)
    return (tostring(value):gsub('["\r\n]', function(char)
        if char == '"' then return '\\"' end
        return ""
    end))
end

function Multipart.attachments(files)
    local attachments = {}
    for index, file in ipairs(files or {}) do
        attachments[index] = file:attachment(index - 1)
    end
    return attachments
end

function Multipart.with_attachments(payload, files)
    local result = {}
    for key, value in pairs(payload or {}) do
        result[key] = value
    end
    if files and #files > 0 and result.attachments == nil then
        result.attachments = Multipart.attachments(files)
    end
    return result
end

-- Builds a multipart/form-data payload supporting optional payload_json,
-- plain form fields (e.g. Create Guild Sticker's name/description/tags),
-- and file parts with either custom field names (file, target_users_file)
-- or Discord's indexed files[n] naming.
function Multipart.build_form(fields, files, payload_json)
    local token = boundary()
    local parts = {}
    local function add(headers, value)
        parts[#parts + 1] = "--" .. token .. "\r\n"
        for key, header_value in pairs(headers) do
            parts[#parts + 1] = key .. ": " .. header_value .. "\r\n"
        end
        parts[#parts + 1] = "\r\n"
        parts[#parts + 1] = value
        parts[#parts + 1] = "\r\n"
    end

    if payload_json ~= nil then
        add({
            ["Content-Disposition"] = 'form-data; name="payload_json"',
            ["Content-Type"] = "application/json",
        }, json.encode(payload_json))
    end

    if fields then
        local keys = {}
        for key in pairs(fields) do
            keys[#keys + 1] = key
        end
        table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
        for _, key in ipairs(keys) do
            local value = fields[key]
            if value ~= nil then
                add({
                    ["Content-Disposition"] = 'form-data; name="' .. escape_header_param(key) .. '"',
                }, tostring(value))
            end
        end
    end

    for index, file in ipairs(files or {}) do
        local field_name = escape_header_param(file.field_name or file.name or ("files[" .. (index - 1) .. "]"))
        local filename = escape_header_param(file.filename or "file")
        add({
            ["Content-Disposition"] = 'form-data; name="' .. field_name .. '"; filename="' .. filename .. '"',
            ["Content-Type"] = file.content_type or "application/octet-stream",
        }, file.data or "")
    end

    parts[#parts + 1] = "--" .. token .. "--\r\n"
    return table.concat(parts), "multipart/form-data; boundary=" .. token
end

function Multipart.build(payload, files)
    return Multipart.build_form(nil, files, payload or {})
end

return Multipart
