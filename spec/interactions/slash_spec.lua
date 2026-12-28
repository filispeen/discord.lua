-- spec/interactions/slash_spec.lua
-- Tests for SlashCommandContext, focused on context menu target resolution

require("spec_helper")

local slash = require("./interactions/slash")

describe("SlashCommandContext", function()
    describe("author and guild resolution", function()
        it("builds author from interaction.member.user for a guild interaction", function()
            local interaction = {
                id = "int1",
                token = "tok1",
                guild_id = "999",
                member = {
                    user = { id = "111", username = "someone" },
                },
                data = { name = "cmd", options = {} },
            }
            local ctx = slash.new(interaction, nil)
            assert.equals("111", ctx.author.id)
            assert.equals("someone", ctx.author.username)
        end)

        it("builds author from interaction.user for a DM interaction", function()
            local interaction = {
                id = "int1",
                token = "tok1",
                user = { id = "111", username = "someone" },
                data = { name = "cmd", options = {} },
            }
            local ctx = slash.new(interaction, nil)
            assert.equals("111", ctx.author.id)
        end)

        it("builds guild as a minimal id table from interaction.guild_id", function()
            local interaction = {
                id = "int1",
                token = "tok1",
                guild_id = "999",
                member = { user = { id = "111" } },
                data = { name = "cmd", options = {} },
            }
            local ctx = slash.new(interaction, nil)
            assert.equals("999", ctx.guild.id)
        end)

        it("leaves guild nil for a DM interaction with no guild_id", function()
            local interaction = {
                id = "int1",
                token = "tok1",
                user = { id = "111" },
                data = { name = "cmd", options = {} },
            }
            local ctx = slash.new(interaction, nil)
            assert.is_nil(ctx.guild)
        end)
    end)

    describe("target resolution for context menu commands", function()
        it("resolves target_user from resolved.members when present", function()
            local interaction = {
                id = "int1",
                token = "tok1",
                data = {
                    name = "mention",
                    target_id = "42",
                    resolved = {
                        members = { ["42"] = { id = "42", nick = "Someone" } },
                    },
                },
            }
            local ctx = slash.new(interaction, nil)
            assert.equals("42", ctx.target_user.id)
        end)

        it("falls back to resolved.users when no member entry exists", function()
            local interaction = {
                id = "int1",
                token = "tok1",
                data = {
                    name = "mention",
                    target_id = "42",
                    resolved = {
                        users = { ["42"] = { id = "42", username = "someone" } },
                    },
                },
            }
            local ctx = slash.new(interaction, nil)
            assert.equals("42", ctx.target_user.id)
        end)

        it("resolves target_message from resolved.messages", function()
            local interaction = {
                id = "int1",
                token = "tok1",
                data = {
                    name = "Show ID",
                    target_id = "99",
                    resolved = {
                        messages = { ["99"] = { id = "99", content = "hi" } },
                    },
                },
            }
            local ctx = slash.new(interaction, nil)
            assert.equals("99", ctx.target_message.id)
        end)

        it("leaves target_user and target_message nil for a regular slash command", function()
            local interaction = {
                id = "int1",
                token = "tok1",
                data = { name = "ping", options = {} },
            }
            local ctx = slash.new(interaction, nil)
            assert.is_nil(ctx.target_user)
            assert.is_nil(ctx.target_message)
        end)
    end)

    it("uploads files in initial and edited interaction responses", function()
        local File = require("./models/file")
        local calls = {}
        local client = {
            application_id = "app1",
            rest = {
                create_interaction_response = function(_self, interaction_id, token, payload, files)
                    calls[#calls + 1] = { kind = "create", id = interaction_id, token = token, payload = payload, files = files }
                end,
                edit_interaction_response = function(_self, application_id, token, payload, files)
                    calls[#calls + 1] = { kind = "edit", id = application_id, token = token, payload = payload, files = files }
                end,
            },
        }
        local ctx = slash.new({ id = "int1", token = "tok1", data = { name = "cmd", options = {} } }, client)
        local file = File.from_bytes("data", "note.txt")

        ctx:respond("hello", { files = { file } })
        ctx:edit("updated", { files = { file } })

        assert.equals("create", calls[1].kind)
        assert.equals("note.txt", calls[1].payload.data.attachments[1].filename)
        assert.equals(file, calls[1].files[1])
        assert.equals("edit", calls[2].kind)
        assert.equals("note.txt", calls[2].payload.attachments[1].filename)
        assert.equals(file, calls[2].files[1])
    end)

    it("falls back to interaction.application_id and preserves existing flags when ephemeral is true", function()
        local calls = {}
        local client = {
            rest = {
                create_interaction_response = function(_self, interaction_id, token, payload)
                    calls[#calls + 1] = { kind = "create", id = interaction_id, token = token, payload = payload }
                end,
                edit_interaction_response = function(_self, application_id, token, payload)
                    calls[#calls + 1] = { kind = "edit", app_id = application_id, token = token, payload = payload }
                end,
            },
        }
        local ctx = slash.new({
            id = "int1",
            token = "tok1",
            application_id = "app_from_interaction",
            data = { name = "cmd", options = {} },
        }, client)

        ctx:respond("secret", { ephemeral = true, flags = 32768, tts = true })
        ctx:edit("edited")

        assert.equals(32768 + 64, calls[1].payload.data.flags)
        assert.is_true(calls[1].payload.data.tts)
        assert.equals("app_from_interaction", calls[2].app_id)
    end)

    describe("SlashCommandContext:get_arg and :require_arg", function()
        it("get_arg returns the default when the argument is missing", function()
            local interaction = { id = "int1", token = "tok1", data = { name = "cmd", options = {} } }
            local ctx = slash.new(interaction, nil)
            assert.equals("fallback", ctx:get_arg("missing", "fallback"))
        end)

        it("require_arg errors when the argument is missing", function()
            local interaction = { id = "int1", token = "tok1", data = { name = "cmd", options = {} } }
            local ctx = slash.new(interaction, nil)
            assert.has_error(function()
                ctx:require_arg("missing")
            end)
        end)

        it("parses a string option into args", function()
            local interaction = {
                id = "int1",
                token = "tok1",
                data = { name = "cmd", options = { { name = "query", type = 3, value = "hello" } } },
            }
            local ctx = slash.new(interaction, nil)
            assert.equals("hello", ctx:require_arg("query"))
        end)

        it("parses a user option via interaction.data.resolved.users, not opt.user", function()
            local interaction = {
                id = "int1",
                token = "tok1",
                data = {
                    name = "greet",
                    options = { { name = "user", type = 6, value = "555" } },
                    resolved = {
                        users = {
                            ["555"] = {
                                id = "555",
                                username = "someone",
                                discriminator = "0",
                                global_name = "Someone",
                            },
                        },
                    },
                },
            }
            local ctx = slash.new(interaction, nil)
            local user = ctx:require_arg("user")
            assert.equals("555", user.id)
            assert.equals("someone", user.username)
            assert.equals("Someone", user.global_name)
        end)

        it("falls back to a bare id table for a user option when resolved has no entry", function()
            local interaction = {
                id = "int1",
                token = "tok1",
                data = {
                    name = "greet",
                    options = { { name = "user", type = 6, value = "555" } },
                },
            }
            local ctx = slash.new(interaction, nil)
            assert.equals("555", ctx:require_arg("user").id)
        end)

        it("parses a channel option via interaction.data.resolved.channels", function()
            local interaction = {
                id = "int1",
                token = "tok1",
                data = {
                    name = "cmd",
                    options = { { name = "channel", type = 7, value = "777" } },
                    resolved = {
                        channels = {
                            ["777"] = { id = "777", type = 0, name = "general" },
                        },
                    },
                },
            }
            local ctx = slash.new(interaction, nil)
            local channel = ctx:require_arg("channel")
            assert.equals("777", channel.id)
            assert.equals("general", channel.name)
        end)

        it("parses a role option via interaction.data.resolved.roles", function()
            local interaction = {
                id = "int1",
                token = "tok1",
                data = {
                    name = "cmd",
                    options = { { name = "role", type = 8, value = "888" } },
                    resolved = {
                        roles = {
                            ["888"] = { id = "888", name = "Admins" },
                        },
                    },
                },
            }
            local ctx = slash.new(interaction, nil)
            local role = ctx:require_arg("role")
            assert.equals("888", role.id)
            assert.equals("Admins", role.name)
        end)

        it("parses a mentionable option resolving to a user", function()
            local interaction = {
                id = "int1",
                token = "tok1",
                data = {
                    name = "cmd",
                    options = { { name = "target", type = 9, value = "555" } },
                    resolved = {
                        users = { ["555"] = { id = "555", username = "someone" } },
                    },
                },
            }
            local ctx = slash.new(interaction, nil)
            local target = ctx:require_arg("target")
            assert.equals("555", target.id)
            assert.equals("user", target.type)
        end)

        it("parses a mentionable option resolving to a role", function()
            local interaction = {
                id = "int1",
                token = "tok1",
                data = {
                    name = "cmd",
                    options = { { name = "target", type = 9, value = "888" } },
                    resolved = {
                        roles = { ["888"] = { id = "888", name = "Admins" } },
                    },
                },
            }
            local ctx = slash.new(interaction, nil)
            local target = ctx:require_arg("target")
            assert.equals("888", target.id)
            assert.equals("role", target.type)
        end)

        it("parses a user option nested inside a subcommand, passing resolved down", function()
            local interaction = {
                id = "int1",
                token = "tok1",
                data = {
                    name = "group",
                    options = {
                        {
                            name = "sub",
                            type = 1,
                            options = { { name = "user", type = 6, value = "555" } },
                        },
                    },
                    resolved = {
                        users = { ["555"] = { id = "555", username = "someone" } },
                    },
                },
            }
            local ctx = slash.new(interaction, nil)
            assert.equals("555", ctx:require_arg("user").id)
        end)
    end)


    describe("member, permissions, and state-aware reply", function()
        it("exposes interaction, member, member_permissions and checks permissions accurately", function()
            local permission = require("./models/permission")
            local interaction = {
                id = "int1",
                token = "tok1",
                guild_id = "999",
                member = {
                    user = { id = "111", username = "mod" },
                    permissions = tostring(permission.MANAGE_GUILD),
                },
                data = { name = "cfg", options = {} },
            }
            local ctx = slash.new(interaction, nil)
            assert.equals(interaction, ctx.interaction)
            assert.equals(interaction.member, ctx.member)
            assert.is_true(ctx:has_permissions("manage_guild"))
            assert.is_true(ctx:has_permissions(permission.MANAGE_GUILD))
            assert.is_false(ctx:has_permissions("ban_members"))

            local admin_ctx = slash.new({
                id = "int2",
                token = "tok2",
                guild_id = "999",
                member = {
                    user = { id = "222" },
                    permissions = tostring(permission.ADMINISTRATOR),
                },
                data = { name = "cfg", options = {} },
            }, nil)
            assert.is_true(admin_ctx:has_permissions("manage_guild"))
            assert.is_true(admin_ctx:has_permissions({ "ban_members", "kick_members" }))

            local dm_ctx = slash.new({
                id = "int3",
                token = "tok3",
                user = { id = "333" },
                data = { name = "cfg", options = {} },
            }, nil)
            assert.is_nil(dm_ctx.member)
            assert.is_false(dm_ctx:has_permissions("manage_guild"))
        end)

        it("routes ctx:reply through respond, edit, and followup based on response state", function()
            local calls = {}
            local client = {
                application_id = "app1",
                rest = {
                    create_interaction_response = function(_self, id, token, payload)
                        table.insert(calls, { kind = "create", payload = payload })
                    end,
                    edit_interaction_response = function(_self, app_id, token, payload)
                        table.insert(calls, { kind = "edit", payload = payload })
                    end,
                    create_followup_message = function(_self, app_id, token, payload)
                        table.insert(calls, { kind = "followup", payload = payload })
                        return { id = "m1", content = payload.content }
                    end,
                },
            }

            -- initial -> respond -> followup
            local ctx1 = slash.new({ id = "1", token = "t1", data = { name = "a", options = {} } }, client)
            ctx1:reply("first")
            ctx1:reply("second")
            assert.equals("create", calls[1].kind)
            assert.equals(4, calls[1].payload.type)
            assert.equals("followup", calls[2].kind)
            assert.equals("second", calls[2].payload.content)

            -- defer -> edit -> followup
            calls = {}
            local ctx2 = slash.new({ id = "2", token = "t2", data = { name = "b", options = {} } }, client)
            ctx2:defer()
            ctx2:reply("after defer")
            ctx2:reply("third")
            assert.equals("create", calls[1].kind)
            assert.equals(5, calls[1].payload.type)
            assert.equals("edit", calls[2].kind)
            assert.equals("after defer", calls[2].payload.content)
            assert.equals("followup", calls[3].kind)

            -- defer(ephemeral=true) + reply(ephemeral=false) -> followup
            calls = {}
            local ctx3 = slash.new({ id = "3", token = "t3", data = { name = "c", options = {} } }, client)
            ctx3:defer({ ephemeral = true })
            ctx3:reply("public followup", { ephemeral = false })
            assert.equals("create", calls[1].kind)
            assert.equals(64, calls[1].payload.data.flags)
            assert.equals("followup", calls[2].kind)
            assert.equals("public followup", calls[2].payload.content)
        end)

        it("parses interaction.entitlements into typed Entitlement instances with http client", function()
            local calls = {}
            local http = {
                post = function(_self, endpoint)
                    calls[#calls + 1] = { method = "POST", endpoint = endpoint }
                end,
                delete = function(_self, endpoint)
                    calls[#calls + 1] = { method = "DELETE", endpoint = endpoint }
                end,
            }
            local client = { rest = { http = http } }
            local ctx = slash.new({
                id = "int1",
                token = "tok1",
                entitlements = {
                    { id = "ent1", sku_id = "sku1", application_id = "app1", type = 8, consumed = false },
                },
                data = { name = "cmd", options = {} },
            }, client)

            assert.equals(1, #ctx.entitlements)
            assert.equals("ent1", ctx.entitlements[1].id)
            assert.equals(http, ctx.entitlements[1].http)
            ctx.entitlements[1]:consume()
            ctx.entitlements[1]:delete()
            assert.is_true(ctx.entitlements[1].consumed)
            assert.equals("/applications/app1/entitlements/ent1/consume", calls[1].endpoint)
            assert.equals("/applications/app1/entitlements/ent1", calls[2].endpoint)

            -- Fresh empty table per context when entitlements are absent
            local empty1 = slash.new({ id = "2", token = "t2", data = { name = "a", options = {} } }, nil)
            local empty2 = slash.new({ id = "3", token = "t3", data = { name = "b", options = {} } }, nil)
            assert.same({}, empty1.entitlements)
            assert.not_equals(empty1.entitlements, empty2.entitlements)
        end)

        it("auto-sets IS_COMPONENTS_V2 flag when sending V2 views via respond, edit, or followup", function()
            local View = require("./ui/view")
            local Button = require("./ui/button")
            local Collapsible = require("./ui/collapsible")
            local TextDisplay = require("./ui/text_display")
            local calls = {}
            local client = {
                application_id = "app1",
                rest = {
                    create_interaction_response = function(_self, _id, _tok, payload)
                        calls[#calls + 1] = { kind = "create", payload = payload }
                    end,
                    edit_interaction_response = function(_self, _app_id, _tok, payload)
                        calls[#calls + 1] = { kind = "edit", payload = payload }
                    end,
                    create_followup_message = function(_self, _app_id, _tok, payload)
                        calls[#calls + 1] = { kind = "followup", payload = payload }
                        return { id = "m1" }
                    end,
                },
            }

            local v2_view = View.new()
            v2_view:add(Collapsible.new({
                items = { { label = "Details", components = { TextDisplay.new({ content = "Body" }) } } },
            }))
            local v1_view = View.new()
            v1_view:add(Button.new({ label = "Click", custom_id = "btn_1" }))

            local ctx = slash.new({ id = "10", token = "t10", data = { name = "v2", options = {} } }, client)
            ctx:respond(nil, { view = v2_view, ephemeral = true })
            ctx:edit(nil, { view = v2_view })
            ctx:send_followup(nil, { view = v2_view })
            ctx:send_followup("plain", { view = v1_view })

            assert.equals(32768 + 64, calls[1].payload.data.flags)
            assert.equals(32768, calls[2].payload.flags)
            assert.equals(32768, calls[3].payload.flags)
            assert.is_nil(calls[4].payload.flags)
        end)
    end)
end)
