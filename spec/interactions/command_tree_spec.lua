-- spec/interactions/command_tree_spec.lua
-- Tests for the application command tree: registration, diffing, sync,
-- and autocomplete dispatch.

require("spec_helper")

local CommandTree = require("./interactions/command_tree")
local ApplicationCommand = require("./interactions/application_command")

-- Minimal http double recording calls and returning canned responses.
local function make_http(responses)
    local calls = {}
    local http = { calls = calls }

    function http:get(endpoint)
        table.insert(calls, { method = "GET", endpoint = endpoint })
        return responses[endpoint] or {}
    end

    function http:post(endpoint, body)
        table.insert(calls, { method = "POST", endpoint = endpoint, body = body })
        return body
    end

    function http:patch(endpoint, body)
        table.insert(calls, { method = "PATCH", endpoint = endpoint, body = body })
        return body
    end

    function http:delete(endpoint)
        table.insert(calls, { method = "DELETE", endpoint = endpoint })
    end

    return http
end

describe("CommandTree", function()
    it("adds and retrieves a global command by name", function()
        local tree = CommandTree.new(make_http({}))
        local cmd = ApplicationCommand.new("ping", "Replies with pong")
        tree:add(cmd)

        assert.equals(cmd, tree:get("ping"))
        assert.is_nil(tree:get("missing"))
    end)

    it("rejects commands with the same name and type in one scope", function()
        local tree = CommandTree.new(make_http({}))
        tree:add(ApplicationCommand.new("ping", "Replies with pong"))

        assert.has_error(function()
            tree:add(ApplicationCommand.new("ping", "Another ping"))
        end, 'Duplicate application command "ping" (type 1) in the global scope')
    end)

    it("allows equal names in distinct command types or scopes", function()
        local tree = CommandTree.new(make_http({}))
        local user_command = ApplicationCommand.new("info", "Shows user info")
        user_command.type = ApplicationCommand.TYPE_USER
        local guild_command = ApplicationCommand.new("info", "Shows guild info")
        guild_command.guild_ids = { "123" }

        tree:add(ApplicationCommand.new("info", "Shows info"))
        tree:add(user_command)
        tree:add(guild_command)

        assert.equals(3, #tree.commands)
    end)

    it("scopes a command lookup to its guild_ids", function()
        local tree = CommandTree.new(make_http({}))
        local cmd = ApplicationCommand.new("ping", "Replies with pong")
        cmd.guild_ids = { "111" }
        tree:add(cmd)

        assert.equals(cmd, tree:get("ping", "111"))
        assert.is_nil(tree:get("ping", "222"))
        assert.is_nil(tree:get("ping"))
    end)

    it("finds a global command even when the lookup passes a guild_id", function()
        local tree = CommandTree.new(make_http({}))
        local cmd = ApplicationCommand.new("ping", "Replies with pong")
        tree:add(cmd)

        assert.equals(cmd, tree:get("ping", "111"))
    end)

    it("registers a changed global command set without clearing it first", function()
        local http = make_http({ ["/applications/1/commands"] = {} })
        local tree = CommandTree.new(http)
        tree:add(ApplicationCommand.new("ping", "Replies with pong"))

        tree:sync("1")

        assert.equals("GET", http.calls[1].method)
        assert.equals("POST", http.calls[2].method)
        assert.equals("ping", http.calls[2].body.name)
    end)

    it("does not update commands when the remote command set already matches", function()
        local remote = {
            { name = "ping", description = "Replies with pong", type = 1 },
        }
        local http = make_http({ ["/applications/1/commands"] = remote })
        local tree = CommandTree.new(http)
        tree:add(ApplicationCommand.new("ping", "Replies with pong"))

        tree:sync("1")

        assert.equals(1, #http.calls)
        assert.equals("GET", http.calls[1].method)
    end)

    it("removes commands that are no longer registered locally", function()
        local remote = {
            { id = "1", name = "ping", description = "Replies with pong", type = 1 },
            { id = "2", name = "old", description = "Old command", type = 1 },
        }
        local http = make_http({ ["/applications/1/commands"] = remote })
        local tree = CommandTree.new(http)
        tree:add(ApplicationCommand.new("ping", "Replies with pong"))

        tree:sync("1")

        assert.equals("DELETE", http.calls[2].method)
        assert.equals("/applications/1/commands/2", http.calls[2].endpoint)
    end)

    it("syncs a command when an option description changes", function()
        local remote = {
            {
                id = "1",
                name = "volume",
                description = "Sets volume",
                type = 1,
                options = {
                    { name = "amount", description = "Old description", type = 4, required = true },
                },
            },
        }
        local http = make_http({ ["/applications/1/commands"] = remote })
        local tree = CommandTree.new(http)
        tree:add(ApplicationCommand.new("volume", "Sets volume", {
            { name = "amount", description = "New description", type = 4, required = true },
        }))

        tree:sync("1")

        assert.equals("PATCH", http.calls[2].method)
    end)

    it("syncs a command when an option removes a previously set field", function()
        local remote = {
            {
                id = "1",
                name = "volume",
                description = "Sets volume",
                type = 1,
                options = {
                    { name = "amount", description = "Level", type = 4, required = true, max_value = 100 },
                },
            },
        }
        local http = make_http({ ["/applications/1/commands"] = remote })
        local tree = CommandTree.new(http)
        tree:add(ApplicationCommand.new("volume", "Sets volume", {
            { name = "amount", description = "Level", type = 4, required = true },
        }))

        tree:sync("1")

        assert.equals("PATCH", http.calls[2].method)
    end)

    it("syncs each guild's commands to their own endpoint", function()
        local http = make_http({})
        local tree = CommandTree.new(http)
        local cmd = ApplicationCommand.new("ping", "Replies with pong")
        cmd.guild_ids = { "111" }
        tree:add(cmd)

        tree:sync("1")

        local hit_guild_endpoint = false
        for _, call in ipairs(http.calls) do
            if call.endpoint == "/applications/1/guilds/111/commands" and call.method == "POST" then
                hit_guild_endpoint = true
            end
        end
        assert.is_true(hit_guild_endpoint)
    end)

    it("dispatches an autocomplete interaction to the focused option's callback", function()
        local tree = CommandTree.new(make_http({}))
        local cmd = ApplicationCommand.new("search", "Search something", {
            { name = "query", type = 3 },
        })

        local received_value
        cmd:set_autocomplete("query", function(ctx)
            received_value = ctx.value
        end)
        tree:add(cmd)

        local handled = tree:dispatch_autocomplete({
            type = 4,
            data = {
                name = "search",
                options = { { name = "query", value = "abc", focused = true } },
            },
        })

        assert.is_true(handled)
        assert.equals("abc", received_value)
    end)

    it("returns false from dispatch_autocomplete when no command matches", function()
        local tree = CommandTree.new(make_http({}))

        local handled = tree:dispatch_autocomplete({
            type = 4,
            data = { name = "missing", options = {} },
        })

        assert.is_false(handled)
    end)

    describe("CommandTree:resolve", function()
        local SlashCommandGroup = require("./interactions/slash_command_group")

        it("resolves a plain ApplicationCommand and its own checks", function()
            local tree = CommandTree.new(make_http({}))
            local check = { name = "owner", func = function() return true end }
            local cmd = ApplicationCommand.new("ping", "Replies with pong")
            cmd.callback = function() end
            cmd.checks = { check }
            tree:add(cmd)

            local resolved, checks = tree:resolve({
                data = { name = "ping", options = {} },
            })

            assert.equals(cmd, resolved)
            assert.equals(1, #checks)
            assert.equals(check, checks[1])
        end)

        it("resolves a global command when the interaction carries a real guild_id", function()
            local tree = CommandTree.new(make_http({}))
            local cmd = ApplicationCommand.new("ping", "Replies with pong")
            cmd.callback = function() end
            tree:add(cmd)

            local resolved = tree:resolve({
                guild_id = "123456789",
                data = { name = "ping", options = {} },
            })

            assert.equals(cmd, resolved)
        end)

        it("disambiguates commands with the same name using interaction.data.type", function()
            local tree = CommandTree.new(make_http({}))
            local slash_cmd = ApplicationCommand.new("info", "Shows info")
            slash_cmd.callback = function() end
            local user_cmd = ApplicationCommand.new("info", "")
            user_cmd.type = ApplicationCommand.TYPE_USER
            user_cmd.callback = function() end

            tree:add(slash_cmd)
            tree:add(user_cmd)

            local resolved_slash = tree:resolve({ data = { name = "info", type = 1 } })
            local resolved_user = tree:resolve({ data = { name = "info", type = 2 } })

            assert.equals(slash_cmd, resolved_slash)
            assert.equals(user_cmd, resolved_user)
        end)

        it("returns nil, {} when no command matches", function()
            local tree = CommandTree.new(make_http({}))
            local resolved, checks = tree:resolve({
                data = { name = "missing", options = {} },
            })
            assert.is_nil(resolved)
            assert.same({}, checks)
        end)

        it("resolves a one level subcommand under a group", function()
            local tree = CommandTree.new(make_http({}))
            local group = SlashCommandGroup.new("math", "Math commands")
            local callback = function() end
            group:command("add", "Adds numbers", callback)
            tree:add(group)

            local resolved, _checks = tree:resolve({
                data = {
                    name = "math",
                    options = { { name = "add", type = 1, options = {} } },
                },
            })

            assert.is_not_nil(resolved)
            assert.equals(callback, resolved.callback)
        end)

        it("resolves a two level subcommand under a subgroup", function()
            local tree = CommandTree.new(make_http({}))
            local group = SlashCommandGroup.new("greetings", "Greetings")
            local subgroup = group:create_subgroup("international", "International greetings")
            local callback = function() end
            subgroup:command("aloha", "Says aloha", callback)
            tree:add(group)

            local resolved = tree:resolve({
                data = {
                    name = "greetings",
                    options = {
                        {
                            name = "international",
                            type = 2,
                            options = { { name = "aloha", type = 1, options = {} } },
                        },
                    },
                },
            })

            assert.is_not_nil(resolved)
            assert.equals(callback, resolved.callback)
        end)

        it("collects group checks before the subcommand's own checks", function()
            local tree = CommandTree.new(make_http({}))
            local group_check = { name = "group_check", func = function() return true end }
            local cmd_check = { name = "cmd_check", func = function() return true end }
            local group = SlashCommandGroup.new("math", "Math", { checks = { group_check } })
            local cmd = group:command("add", "Adds numbers", function() end, { checks = { cmd_check } })
            tree:add(group)

            local resolved, checks = tree:resolve({
                data = {
                    name = "math",
                    options = { { name = "add", type = 1, options = {} } },
                },
            })

            assert.equals(cmd, resolved)
            assert.equals(2, #checks)
            assert.equals(group_check, checks[1])
            assert.equals(cmd_check, checks[2])
        end)

        it("returns nil, {} when the subcommand path doesn't resolve", function()
            local tree = CommandTree.new(make_http({}))
            local group = SlashCommandGroup.new("math", "Math commands")
            group:command("add", "Adds numbers", function() end)
            tree:add(group)

            local resolved, checks = tree:resolve({
                data = {
                    name = "math",
                    options = { { name = "subtract", type = 1, options = {} } },
                },
            })

            assert.is_nil(resolved)
            assert.same({}, checks)
        end)
    end)

    describe("CommandTree:dispatch_autocomplete with SlashCommandGroup", function()
        local SlashCommandGroup = require("./interactions/slash_command_group")

        it("dispatches autocomplete for a subcommand one level under a group", function()
            local tree = CommandTree.new(make_http({}))
            local group = SlashCommandGroup.new("math", "Math commands")
            local received_value
            local cmd = group:command("add", "Adds numbers", function() end, {
                options = { { name = "query", type = 3 } },
            })
            cmd:set_autocomplete("query", function(ctx)
                received_value = ctx.value
            end)
            tree:add(group)

            local handled = tree:dispatch_autocomplete({
                type = 4,
                data = {
                    name = "math",
                    options = {
                        {
                            name = "add",
                            type = 1,
                            options = { { name = "query", value = "abc", focused = true } },
                        },
                    },
                },
            })

            assert.is_true(handled)
            assert.equals("abc", received_value)
        end)

        it("dispatches autocomplete for a subcommand two levels under a subgroup", function()
            local tree = CommandTree.new(make_http({}))
            local group = SlashCommandGroup.new("greetings", "Greetings")
            local subgroup = group:create_subgroup("international", "International greetings")
            local received_value
            local cmd = subgroup:command("aloha", "Says aloha", function() end, {
                options = { { name = "name", type = 3 } },
            })
            cmd:set_autocomplete("name", function(ctx)
                received_value = ctx.value
            end)
            tree:add(group)

            local handled = tree:dispatch_autocomplete({
                type = 4,
                data = {
                    name = "greetings",
                    options = {
                        {
                            name = "international",
                            type = 2,
                            options = {
                                {
                                    name = "aloha",
                                    type = 1,
                                    options = { { name = "name", value = "world", focused = true } },
                                },
                            },
                        },
                    },
                },
            })

            assert.is_true(handled)
            assert.equals("world", received_value)
        end)

        it("gives the autocomplete callback access to sibling options via ctx.options inside a group", function()
            local tree = CommandTree.new(make_http({}))
            local group = SlashCommandGroup.new("ac_example", "Autocomplete example group")
            local received_color
            local cmd = group:command("pick", "Pick an animal", function() end, {
                options = {
                    { name = "color", type = 3 },
                    { name = "animal", type = 3 },
                },
            })
            cmd:set_autocomplete("animal", function(ctx)
                received_color = ctx.options["color"]
            end)
            tree:add(group)

            local handled = tree:dispatch_autocomplete({
                type = 4,
                data = {
                    name = "ac_example",
                    options = {
                        {
                            name = "pick",
                            type = 1,
                            options = {
                                { name = "color", value = "red" },
                                { name = "animal", value = "car", focused = true },
                            },
                        },
                    },
                },
            })

            assert.is_true(handled)
            assert.equals("red", received_color)
        end)

        it("returns false when the subcommand path doesn't resolve to any command", function()
            local tree = CommandTree.new(make_http({}))
            local group = SlashCommandGroup.new("math", "Math commands")
            group:command("add", "Adds numbers", function() end)
            tree:add(group)

            local handled = tree:dispatch_autocomplete({
                type = 4,
                data = {
                    name = "math",
                    options = { { name = "subtract", type = 1, options = {} } },
                },
            })

            assert.is_false(handled)
        end)

        it("returns false when the resolved subcommand has no matching autocomplete callback", function()
            local tree = CommandTree.new(make_http({}))
            local group = SlashCommandGroup.new("math", "Math commands")
            group:command("add", "Adds numbers", function() end, {
                options = { { name = "query", type = 3 } },
            })
            tree:add(group)

            local handled = tree:dispatch_autocomplete({
                type = 4,
                data = {
                    name = "math",
                    options = {
                        {
                            name = "add",
                            type = 1,
                            options = { { name = "query", value = "abc", focused = true } },
                        },
                    },
                },
            })

            assert.is_false(handled)
        end)
    end)
end)
