local class = require("../core/class")
local Item = require("./item")

local FileUpload = class("FileUpload", Item)

function FileUpload.new(opts)
    opts = opts or {}
    local self = setmetatable(Item.new("file_upload"), FileUpload)

    if opts.custom_id ~= nil and #tostring(opts.custom_id) > 100 then
        error("FileUpload custom_id must be 100 characters or fewer", 0)
    end
    if opts.min_values ~= nil and (opts.min_values < 0 or opts.min_values > 10) then
        error("FileUpload min_values must be between 0 and 10", 0)
    end
    if opts.max_values ~= nil and (opts.max_values < 1 or opts.max_values > 10) then
        error("FileUpload max_values must be between 1 and 10", 0)
    end
    if opts.min_values ~= nil and opts.max_values ~= nil and opts.min_values > opts.max_values then
        error("FileUpload min_values cannot exceed max_values", 0)
    end

    self.custom_id = opts.custom_id or ("file_upload_" .. tostring(math.random(1, 1e9)))
    self.min_values = opts.min_values
    self.max_values = opts.max_values
    self.required = opts.required
    self.id = opts.id
    self.values = nil
    self.v2 = true

    return self
end

function FileUpload:refresh_state(data)
    self.values = data and data.values or nil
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
    if self.id ~= nil then
        component.id = self.id
    end
    return component
end

return FileUpload
