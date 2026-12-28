-- spec/interactions/option_spec.lua
-- Tests for discord.option builders

require("spec_helper")

local discord = require("init")
local option = require("./interactions/option")
local enums = require("./core/enums")

describe("discord.option", function()
    it("is exported on the root discord module", function()
        assert.is_table(discord.option)
        assert.is_function(discord.option.string)
        assert.same(option.string('q', 'Query'), discord.option.string('q', 'Query'))
    end)

    it("builds all option types with correct Discord OPTION_TYPE values", function()
        assert.same({ name = "q", description = "Query", type = enums.OPTION_TYPE.STRING }, option.string("q", "Query"))
        assert.same({ name = "n", description = "Count", type = enums.OPTION_TYPE.INTEGER }, option.int("n", "Count"))
        assert.same({ name = "n", description = "Count", type = enums.OPTION_TYPE.INTEGER }, option.integer("n", "Count"))
        assert.same({ name = "x", description = "Ratio", type = enums.OPTION_TYPE.NUMBER }, option.number("x", "Ratio"))
        assert.same({ name = "f", description = "Flag", type = enums.OPTION_TYPE.BOOLEAN }, option.bool("f", "Flag"))
        assert.same({ name = "f", description = "Flag", type = enums.OPTION_TYPE.BOOLEAN }, option.boolean("f", "Flag"))
        assert.same({ name = "u", description = "User", type = enums.OPTION_TYPE.USER }, option.user("u", "User"))
        assert.same({ name = "c", description = "Channel", type = enums.OPTION_TYPE.CHANNEL }, option.channel("c", "Channel"))
        assert.same({ name = "r", description = "Role", type = enums.OPTION_TYPE.ROLE }, option.role("r", "Role"))
        assert.same({ name = "m", description = "Target", type = enums.OPTION_TYPE.MENTIONABLE }, option.mentionable("m", "Target"))
        assert.same({ name = "a", description = "File", type = enums.OPTION_TYPE.ATTACHMENT }, option.attachment("a", "File"))
    end)

    it("normalizes shorthand and full choices", function()
        local opt = option.string("mode", "Playback mode", {
            required = true,
            choices = {
                "off",
                { name = "Track", value = "track" },
                { name = "Queue" },
            },
        })

        assert.is_true(opt.required)
        assert.same({
            { name = "off", value = "off" },
            { name = "Track", value = "track" },
            { name = "Queue", value = "Queue" },
        }, opt.choices)
    end)

    it("supports numeric shorthand choices and min/max aliases", function()
        local opt = option.int("volume", "Volume percent", {
            min = 0,
            max = 100,
            choices = { 25, 50, 100 },
        })

        assert.equals(0, opt.min_value)
        assert.equals(100, opt.max_value)
        assert.same({
            { name = "25", value = 25 },
            { name = "50", value = 50 },
            { name = "100", value = 100 },
        }, opt.choices)
    end)

    it("prefers explicit min_value/max_value over min/max and forwards extra fields", function()
        local opt = option.string("title", "Title", {
            min_length = 2,
            max_length = 40,
            autocomplete = true,
            name_localizations = { uk = "назва" },
            description_localizations = { uk = "Назва елемента" },
        })
        assert.equals(2, opt.min_length)
        assert.equals(40, opt.max_length)
        assert.is_true(opt.autocomplete)
        assert.same({ uk = "назва" }, opt.name_localizations)
        assert.same({ uk = "Назва елемента" }, opt.description_localizations)

        local num = option.number("rate", "Rate", {
            min = 1,
            min_value = 0.5,
            max = 10,
            max_value = 5.5,
        })
        assert.equals(0.5, num.min_value)
        assert.equals(5.5, num.max_value)

        local ch = option.channel("dest", "Destination", {
            channel_types = { 0, 2 },
        })
        assert.same({ 0, 2 }, ch.channel_types)
    end)

    it("validates name, description, opts, and choices", function()
        assert.has_error(function() option.string("", "desc") end)
        assert.has_error(function() option.string(nil, "desc") end)
        assert.has_error(function() option.string("q", "") end)
        assert.has_error(function() option.string("q", nil) end)
        assert.has_error(function() option.string("q", "desc", "bad") end)
        assert.has_error(function() option.string("q", "desc", { choices = "bad" }) end)
        assert.has_error(function() option.string("q", "desc", { choices = { {} } }) end)
    end)

    it("maps min/max to min_length/max_length for string options and preserves falsy/zero choice values", function()
        local s = option.string("nick", "Nickname", { min = 3, max = 32 })
        assert.equals(3, s.min_length)
        assert.equals(32, s.max_length)
        assert.is_nil(s.min_value)
        assert.is_nil(s.max_value)

        local c = option.string("opt", "Choice", {
            choices = {
                { name = "Empty", value = "", name_localizations = { uk = "Порожньо" } },
                { name = "Zero", value = 0 },
                { name = "FalseVal", value = false },
            },
        })
        assert.same({
            { name = "Empty", value = "", name_localizations = { uk = "Порожньо" } },
            { name = "Zero", value = 0 },
            { name = "FalseVal", value = false },
        }, c.choices)
    end)

    it("rejects combining choices with autocomplete = true", function()
        assert.has_error(function()
            option.string("q", "Query", { choices = { "a" }, autocomplete = true })
        end)
    end)

    it("supports and validates file_types on attachment options", function()
        local opt = option.attachment("doc", "Document", {
            required = true,
            file_types = { "image", "video", "audio", ".pdf", ".png" },
        })
        assert.same({ "image", "video", "audio", ".pdf", ".png" }, opt.file_types)

        -- Reject > 10 entries
        local too_many = {}
        for i = 1, 11 do
            too_many[i] = ".t" .. tostring(i)
        end
        assert.has_error(function()
            option.attachment("doc", "Document", { file_types = too_many })
        end)

        -- Reject invalid formats
        assert.has_error(function()
            option.attachment("doc", "Document", { file_types = { "pdf" } })
        end)
        assert.has_error(function()
            option.attachment("doc", "Document", { file_types = { "." } })
        end)
        assert.has_error(function()
            option.attachment("doc", "Document", { file_types = { "" } })
        end)
        assert.has_error(function()
            option.attachment("doc", "Document", { file_types = "image" })
        end)
        assert.has_error(function()
            option.attachment("doc", "Document", { file_types = { a = "image" } })
        end)
        assert.has_error(function()
            option.attachment("doc", "Document", { file_types = {} })
        end)
        assert.has_error(function()
            option.attachment("doc", "Document", { file_types = { ". " } })
        end)
        assert.has_error(function()
            option.attachment("doc", "Document", { file_types = { ".." } })
        end)

        -- Deduplicates and lowercases valid entries, rejects multi-dot extensions
        local deduped = option.attachment("doc", "Document", {
            file_types = { "IMAGE", ".PDF", ".pdf", "image" },
        })
        assert.same({ "image", ".pdf" }, deduped.file_types)
        assert.has_error(function()
            option.attachment("doc", "Document", { file_types = { ".tar.gz" } })
        end)

        -- Reject on non-attachment option
        assert.has_error(function()
            option.string("name", "Name", { file_types = { "image" } })
        end)
    end)

    it("preserves file_types in ApplicationCommand:to_dict() and CommandTree diff", function()
        local ApplicationCommand = require("./interactions/application_command")
        local CommandTree = require("./interactions/command_tree")

        local cmd = ApplicationCommand.new("upload", "Upload a file", {
            option.attachment("file", "File to upload", {
                required = true,
                file_types = { "image", ".pdf" },
            }),
        })
        local dict = cmd:to_dict()
        assert.same({ "image", ".pdf" }, dict.options[1].file_types)

        -- CommandTree diff should detect file_types change and issue PATCH
        local calls = {}
        local remote = {
            {
                id = "cmd1",
                type = 1,
                name = "upload",
                description = "Upload a file",
                options = {
                    {
                        type = enums.OPTION_TYPE.ATTACHMENT,
                        name = "file",
                        description = "File to upload",
                        required = true,
                        file_types = { "image" },
                    },
                },
            },
        }
        local http = {
            get = function() return remote end,
            patch = function(_self, endpoint, payload)
                calls[#calls + 1] = { method = "PATCH", endpoint = endpoint, payload = payload }
                return payload
            end,
            post = function(_self, endpoint, payload)
                calls[#calls + 1] = { method = "POST", endpoint = endpoint, payload = payload }
                return payload
            end,
            delete = function(_self, endpoint)
                calls[#calls + 1] = { method = "DELETE", endpoint = endpoint }
            end,
        }
        local tree = CommandTree.new(http)
        tree:add(cmd)
        tree:sync("app1")

        assert.equals(1, #calls)
        assert.equals("PATCH", calls[1].method)
        assert.same({ "image", ".pdf" }, calls[1].payload.options[1].file_types)

        -- When remote already matches file_types, no PATCH should happen
        calls = {}
        remote[1].options[1].file_types = { "image", ".pdf" }
        tree:sync("app1")
        assert.equals(0, #calls)
    end)
end)
