-- spec/interactions/application_command_spec.lua
-- Tests for ApplicationCommand construction and Discord API serialization.

require("spec_helper")

local ApplicationCommand = require("./interactions/application_command")
local Permissions = require("./models/permission").Permissions

describe("ApplicationCommand", function()
    it("serializes a command with no options", function()
        local cmd = ApplicationCommand.new("ping", "Replies with pong")
        local dict = cmd:to_dict()

        assert.equals("ping", dict.name)
        assert.equals("Replies with pong", dict.description)
        assert.equals(1, dict.type)
        assert.is_nil(dict.options)
    end)

    it("serializes options with required and choices", function()
        local cmd = ApplicationCommand.new("echo", "Echoes text", {
            { name = "text", type = 3, description = "Text to echo", required = true },
        })
        local dict = cmd:to_dict()

        assert.equals(1, #dict.options)
        assert.equals("text", dict.options[1].name)
        assert.is_true(dict.options[1].required)
    end)

    it("rejects a single option table instead of an array", function()
        assert.has_error(function()
            ApplicationCommand.new("echo", "Echoes text", {
                name = "text",
                type = 3,
            })
        end, "ApplicationCommand options must be an array: { { name = ..., type = ... } }")
    end)

    it("marks an option autocomplete true once a callback is set", function()
        local cmd = ApplicationCommand.new("search", "Search", {
            { name = "query", type = 3 },
        })
        cmd:set_autocomplete("query", function() end)

        local dict = cmd:to_dict()
        assert.is_true(dict.options[1].autocomplete)
    end)

    it("does not mark autocomplete for options without a callback", function()
        local cmd = ApplicationCommand.new("search", "Search", {
            { name = "query", type = 3 },
        })

        local dict = cmd:to_dict()
        assert.is_nil(dict.options[1].autocomplete)
    end)

    it("omits description for USER and MESSAGE context menu commands", function()
        local user_cmd = ApplicationCommand.new("User Info", "Should not be serialized")
        user_cmd.type = ApplicationCommand.TYPE_USER
        user_cmd.description_localizations = { uk = "Опис" }

        local dict = user_cmd:to_dict()
        assert.equals("User Info", dict.name)
        assert.equals(ApplicationCommand.TYPE_USER, dict.type)
        assert.is_nil(dict.description)
        assert.is_nil(dict.description_localizations)
    end)

    it("serializes high default_member_permissions numbers without scientific notation", function()
        local cases = {
            { value = Permissions.SET_VOICE_CHANNEL_STATUS, expected = "281474976710656" },
            { value = Permissions.BYPASS_SLOWMODE, expected = "4503599627370496" },
            { value = Permissions.all().value, expected = string.format("%.0f", Permissions.all().value) },
        }

        for _, case in ipairs(cases) do
            local cmd = ApplicationCommand.new("mod", "Mod command")
            cmd.default_member_permissions = case.value

            local dict = cmd:to_dict()
            assert.equals(case.expected, dict.default_member_permissions)
            assert.is_nil(dict.default_member_permissions:find("[eE]"))
        end
    end)

    it("serializes Permissions objects, zero, and strings for default_member_permissions", function()
        local obj_cmd = ApplicationCommand.new("mod", "Mod command")
        obj_cmd.default_member_permissions = Permissions.new(Permissions.BYPASS_SLOWMODE)
        assert.equals("4503599627370496", obj_cmd:to_dict().default_member_permissions)

        local zero_cmd = ApplicationCommand.new("mod", "Mod command")
        zero_cmd.default_member_permissions = 0
        assert.equals("0", zero_cmd:to_dict().default_member_permissions)

        local str_cmd = ApplicationCommand.new("mod", "Mod command")
        str_cmd.default_member_permissions = "4503599627370496"
        assert.equals("4503599627370496", str_cmd:to_dict().default_member_permissions)
    end)
end)
