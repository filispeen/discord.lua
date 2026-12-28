local class = require("../core/class")
local json = require("../core/json_compat")
local validation = require("../core/validation")
local Item = require("./item")

local FileUpload = class("FileUpload", Item)

function FileUpload.new(opts)
    opts = opts or {}
    local self = setmetatable(Item.new("file_upload"), FileUpload)

    local custom_id
    if opts.custom_id ~= nil then
        custom_id = tostring(opts.custom_id)
        local id_len = validation.utf8_len(custom_id)
        if id_len < 1 or id_len > 100 then
            error("FileUpload custom_id must be between 1 and 100 characters", 0)
        end
    else
        custom_id = "file_upload_" .. tostring(math.random(1, 1e9))
    end
    if opts.min_values ~= nil then
        if type(opts.min_values) ~= "number" or math.floor(opts.min_values) ~= opts.min_values
            or opts.min_values < 0 or opts.min_values > 10 then
            error("FileUpload min_values must be between 0 and 10", 0)
        end
    end
    if opts.max_values ~= nil then
        if type(opts.max_values) ~= "number" or math.floor(opts.max_values) ~= opts.max_values
            or opts.max_values < 1 or opts.max_values > 10 then
            error("FileUpload max_values must be between 1 and 10", 0)
        end
    end
    if opts.min_values ~= nil and opts.max_values ~= nil and opts.min_values > opts.max_values then
        error("FileUpload min_values cannot exceed max_values", 0)
    end
    if opts.required ~= nil and type(opts.required) ~= "boolean" then
        error("FileUpload required must be a boolean", 0)
    end
    if opts.min_values == 0 and opts.required ~= false then
        error("FileUpload min_values must be at least 1 when required is true or omitted", 0)
    end

    self.custom_id = custom_id
    self.min_values = opts.min_values
    self.max_values = opts.max_values
    self.required = opts.required
    self.file_types = validation.normalize_file_types(opts.file_types, "FileUpload")
    self.id = opts.id
    self.values = nil
    self.v2 = true

    return self
end

function FileUpload:refresh_state(data)
    if data == nil or data.values == nil or data.values == json.null then
        self.values = nil
    else
        self.values = data.values
    end
    return self
end

function FileUpload:to_component()
    local component = {
        type = 19,
        custom_id = self.custom_id,
    }
    if self.min_values ~= nil then
        component.min_values = self.min_values
    end
    if self.max_values ~= nil then
        component.max_values = self.max_values
    end
    if self.required ~= nil then
        component.required = self.required
    end
    if self.file_types ~= nil then
        component.file_types = self.file_types
    end
    if self.id ~= nil then
        component.id = self.id
    end
    return component
end

return FileUpload
