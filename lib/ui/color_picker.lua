-- lib/ui/color_picker.lua
-- ColorPicker modal component (type 28). Must be wrapped inside a Label (type 18).
--
-- Public Contract:
--   ColorPicker.new(opts) -> ColorPicker
--     opts.custom_id: string or nil (1-100 chars, auto-generated if omitted)
--     opts.required: boolean or nil
--     opts.default: integer RGB (0x000000..0xFFFFFF) or nil
--     opts.id: optional 32-bit integer
--
--   color_picker:refresh_state(data) -> self
--     Updates self.value from MODAL_SUBMIT component data (nil for nil/json.null, preserves 0).
--
--   color_picker:to_component() -> table
--     Serializes to Discord ColorPicker component payload (type 28).

local class = require("../core/class")
local json = require("../core/json_compat")
local validation = require("../core/validation")
local Item = require("./item")

local ColorPicker = class("ColorPicker", Item)

function ColorPicker.new(opts)
    opts = opts or {}
    local self = setmetatable(Item.new("color_picker"), ColorPicker)

    local custom_id
    if opts.custom_id ~= nil then
        custom_id = tostring(opts.custom_id)
        local id_len = validation.utf8_len(custom_id)
        if id_len < 1 or id_len > 100 then
            error("ColorPicker custom_id must be between 1 and 100 characters", 0)
        end
    else
        custom_id = "color_picker_" .. tostring(math.random(1, 1e9))
    end
    if opts.required ~= nil and type(opts.required) ~= "boolean" then
        error("ColorPicker required must be a boolean", 0)
    end
    if opts.default ~= nil then
        if type(opts.default) ~= "number" or math.floor(opts.default) ~= opts.default
            or opts.default < 0 or opts.default > 0xFFFFFF then
            error("ColorPicker default must be an integer between 0x000000 and 0xFFFFFF", 0)
        end
    end

    self.custom_id = custom_id
    self.required = opts.required
    self.default = opts.default
    self.id = opts.id
    self.value = nil
    self.v2 = true

    return self
end

function ColorPicker:refresh_state(data)
    if data == nil or data.value == nil or data.value == json.null then
        self.value = nil
    else
        self.value = data.value
    end
    return self
end

function ColorPicker:to_component()
    local component = {
        type = 28,
        custom_id = self.custom_id,
    }
    if self.id ~= nil then
        component.id = self.id
    end
    if self.required ~= nil then
        component.required = self.required
    end
    if self.default ~= nil then
        component.default = self.default
    end
    return component
end

return ColorPicker
