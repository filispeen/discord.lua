require("spec_helper")

local discord = require("init")
local ColorPicker = require("./ui/color_picker")
local Label = require("./ui/label")
local Modal = require("./ui/modal")
local ComponentContext = require("./interactions/component_context")
local json = require("./core/json_compat")

describe("ColorPicker", function()
    it("is exported on discord.ui and generates default custom_id", function()
        assert.equals(ColorPicker, discord.ui.ColorPicker)
        local picker = ColorPicker.new()
        assert.is_string(picker.custom_id)
        assert.is_truthy(picker.custom_id:match("^color_picker_"))
        assert.is_true(picker.v2)
    end)

    it("validates custom_id, required, and default RGB bounds", function()
        local black = ColorPicker.new({ custom_id = "c_black", default = 0 })
        assert.equals(0, black.default)
        local white = ColorPicker.new({ custom_id = "c_white", default = 0xFFFFFF })
        assert.equals(0xFFFFFF, white.default)

        assert.has_error(function() ColorPicker.new({ default = -1 }) end)
        assert.has_error(function() ColorPicker.new({ default = 0x1000000 }) end)
        assert.has_error(function() ColorPicker.new({ default = 1.5 }) end)
        assert.has_error(function() ColorPicker.new({ default = "#ff0000" }) end)
        assert.has_error(function() ColorPicker.new({ required = "yes" }) end)
        assert.has_error(function() ColorPicker.new({ custom_id = "" }) end)
        assert.has_error(function() ColorPicker.new({ custom_id = string.rep("a", 101) }) end)
    end)

    it("serializes inside Label and Modal:to_component()", function()
        local picker = ColorPicker.new({
            custom_id = "accent_color",
            required = false,
            default = 0x5865F2,
            id = 7,
        })
        local modal = Modal.new({ title = "Theme Settings", custom_id = "theme_modal" })
        modal:add_item(Label.new({
            text = "Accent Color",
            description = "Pick your primary theme color",
            component = picker,
        }))

        local payload = modal:to_component()
        assert.equals("Theme Settings", payload.title)
        assert.equals(18, payload.components[1].type)
        local inner = payload.components[1].component
        assert.equals(28, inner.type)
        assert.equals("accent_color", inner.custom_id)
        assert.is_false(inner.required)
        assert.equals(0x5865F2, inner.default)
        assert.equals(7, inner.id)
    end)

    it("refreshes state for RGB int (including 0), nil, and json.null", function()
        local picker = ColorPicker.new({ custom_id = "pick" })

        picker:refresh_state({ value = 0x112233 })
        assert.equals(0x112233, picker.value)

        picker:refresh_state({ value = 0 })
        assert.equals(0, picker.value)

        picker:refresh_state({ value = json.null })
        assert.is_nil(picker.value)

        picker:refresh_state({ value = nil })
        assert.is_nil(picker.value)

        picker:refresh_state(nil)
        assert.is_nil(picker.value)
    end)

    it("extracts values in ComponentContext for MODAL_SUBMIT preserving 0 and ignoring json.null", function()
        local ctx = ComponentContext.new({
            id = "m1",
            token = "tok1",
            data = {
                custom_id = "theme_modal",
                components = {
                    {
                        type = 18,
                        component = { type = 28, custom_id = "bg", value = 0 },
                    },
                    {
                        type = 18,
                        component = { type = 28, custom_id = "fg", value = 0xFFFFFF },
                    },
                    {
                        type = 18,
                        component = { type = 28, custom_id = "opt_color", value = json.null },
                    },
                },
            },
        }, nil)

        assert.equals(0, ctx.values_by_id["bg"])
        assert.equals(0xFFFFFF, ctx.values_by_id["fg"])
        assert.is_nil(ctx.values_by_id["opt_color"])
    end)
end)
