-- spec/interactions/component_context_spec.lua
-- Tests for ComponentContext, the response helper for button/select
-- (MESSAGE_COMPONENT) interactions.

require("spec_helper")

local ComponentContext = require("./interactions/component_context")

local function make_client(calls)
    return {
        rest = {
            create_interaction_response = function(_self, interaction_id, interaction_token, payload)
                table.insert(calls, {
                    interaction_id = interaction_id,
                    interaction_token = interaction_token,
                    payload = payload,
                })
            end,
        },
    }
end

describe("ComponentContext", function()
    it("copies fields from the raw interaction onto itself", function()
        local ctx = ComponentContext.new({ id = "1", token = "tok", data = { custom_id = "vote_up" } }, nil)

        assert.equals("vote_up", ctx.custom_id)
        assert.equals("1", ctx.interaction_id)
        assert.equals("tok", ctx.interaction_token)
    end)

    it("hoists component_type and values from interaction.data alongside custom_id", function()
        local ctx = ComponentContext.new({
            id = "1",
            token = "tok",
            data = { custom_id = "pick_color", component_type = 3, values = { "red", "blue" } },
        }, nil)

        assert.equals(3, ctx.component_type)
        assert.same({ "red", "blue" }, ctx.values)
    end)

    it("respond sends a type 4 CHANNEL_MESSAGE_WITH_SOURCE response", function()
        local calls = {}
        local client = make_client(calls)
        local ctx = ComponentContext.new({ id = "1", token = "tok", data = { custom_id = "vote_up" } }, client)

        ctx:respond("Thanks for voting!")

        assert.equals(1, #calls)
        assert.equals(4, calls[1].payload.type)
        assert.equals("Thanks for voting!", calls[1].payload.data.content)
    end)

    it("update sends a type 7 UPDATE_MESSAGE response", function()
        local calls = {}
        local client = make_client(calls)
        local ctx = ComponentContext.new({ id = "1", token = "tok", data = { custom_id = "vote_up" } }, client)

        ctx:update("Votes: 5")

        assert.equals(7, calls[1].payload.type)
        assert.equals("Votes: 5", calls[1].payload.data.content)
    end)

    it("respond sets the ephemeral flag when requested", function()
        local calls = {}
        local client = make_client(calls)
        local ctx = ComponentContext.new({ id = "1", token = "tok" }, client)

        ctx:respond("Only you can see this", { ephemeral = true })

        assert.equals(64, calls[1].payload.data.flags)
    end)

    it("defer sends type 6 DEFERRED_UPDATE_MESSAGE by default", function()
        local calls = {}
        local client = make_client(calls)
        local ctx = ComponentContext.new({ id = "1", token = "tok" }, client)

        ctx:defer()

        assert.equals(6, calls[1].payload.type)
    end)

    it("defer sends type 5 when with_message is set", function()
        local calls = {}
        local client = make_client(calls)
        local ctx = ComponentContext.new({ id = "1", token = "tok" }, client)

        ctx:defer({ with_message = true })

        assert.equals(5, calls[1].payload.type)
    end)

    it("defer preserves flags with ephemeral and edit falls back to interaction.application_id", function()
        local calls = {}
        local client = {
            rest = {
                create_interaction_response = function(_self, interaction_id, interaction_token, payload)
                    table.insert(calls, { kind = "create", interaction_id = interaction_id, payload = payload })
                end,
                edit_interaction_response = function(_self, application_id, interaction_token, payload)
                    table.insert(calls, { kind = "edit", application_id = application_id, payload = payload })
                end,
            },
        }
        local ctx = ComponentContext.new({ id = "1", token = "tok", application_id = "app_fallback" }, client)

        ctx:defer({ with_message = true, ephemeral = true, flags = 32768 })
        ctx:edit("updated")

        assert.equals(5, calls[1].payload.type)
        assert.equals(32768 + 64, calls[1].payload.data.flags)
        assert.equals("app_fallback", calls[2].application_id)
    end)

    it("errors when responding without a rest client attached", function()
        local ctx = ComponentContext.new({ id = "1", token = "tok" }, nil)

        assert.has_error(function()
            ctx:respond("hi")
        end)
    end)


    it("exposes author, member, guild, has_permissions, normalizes Embed/View, and supports state-aware reply", function()
        local Embed = require("./models/embed")
        local View = require("./ui/view")
        local Button = require("./ui/button")
        local permission = require("./models/permission")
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
                end,
            },
        }
        local raw = {
            id = "10",
            token = "tok10",
            guild_id = "555",
            member = {
                user = { id = "777", username = "clicker" },
                permissions = tostring(permission.MANAGE_GUILD),
            },
            data = { custom_id = "btn_1", component_type = 2 },
        }
        local ctx = ComponentContext.new(raw, client)
        assert.equals(raw, ctx.interaction)
        assert.equals("777", ctx.author.id)
        assert.equals("555", ctx.guild.id)
        assert.is_true(ctx:has_permissions("manage_guild"))
        assert.is_false(ctx:has_permissions("ban_members"))

        local view = View.new()
        view:add(Button.new({ label = "Next", custom_id = "next" }))
        ctx:reply("hello", { embeds = { Embed.new({ title = "Card" }) }, view = view })
        ctx:reply("second")

        assert.equals("create", calls[1].kind)
        assert.equals("Card", calls[1].payload.data.embeds[1].title)
        assert.is_table(calls[1].payload.data.components)
        assert.equals("followup", calls[2].kind)

        calls = {}
        local ctx2 = ComponentContext.new(raw, client)
        ctx2:defer({ with_message = true, ephemeral = true })
        ctx2:reply("non-ephemeral", { ephemeral = false })
        assert.equals("create", calls[1].kind)
        assert.equals("followup", calls[2].kind)
    end)

    it("parses interaction.entitlements into typed Entitlement instances with http client", function()
        local calls = {}
        local http = {
            post = function(_self, endpoint)
                calls[#calls + 1] = endpoint
            end,
        }
        local bot = { client = { http = http } }
        local ctx = ComponentContext.new({
            id = "11",
            token = "tok11",
            entitlements = {
                { id = "ent2", sku_id = "sku2", application_id = "app2", type = 8 },
            },
            data = { custom_id = "btn_1", component_type = 2 },
        }, bot)

        assert.equals(1, #ctx.entitlements)
        assert.equals("ent2", ctx.entitlements[1].id)
        assert.equals(http, ctx.entitlements[1].http)
        ctx.entitlements[1]:consume()
        assert.equals("/applications/app2/entitlements/ent2/consume", calls[1])

        local empty_ctx = ComponentContext.new({ id = "12", token = "tok12" }, nil)
        assert.same({}, empty_ctx.entitlements)
    end)

    it("resolves FileUpload modal attachments and sets IS_COMPONENTS_V2 for V2 views", function()
        local ctx = ComponentContext.new({
            id = "13",
            token = "tok13",
            type = 5,
            data = {
                custom_id = "upload_modal",
                resolved = {
                    attachments = {
                        ["att_1"] = { id = "att_1", filename = "report.pdf", size = 2048 },
                    },
                },
                components = {
                    {
                        type = 18,
                        component = {
                            type = 19,
                            custom_id = "files",
                            values = { "att_1", "att_missing" },
                        },
                    },
                },
            },
        }, nil)

        assert.same({ "att_1", "att_missing" }, ctx.values_by_id.files)
        assert.equals("report.pdf", ctx.attachments_by_id.files[1].filename)
        assert.equals("att_missing", ctx.attachments_by_id.files[2].id)
        assert.equals(2, #ctx:get_attachments("files"))
        assert.same({}, ctx:get_attachments("other"))

        local Collapsible = require("./ui/collapsible")
        local TextDisplay = require("./ui/text_display")
        local captured
        local client = {
            rest = {
                create_interaction_response = function(_self, _id, _tok, payload)
                    captured = payload
                end,
            },
        }
        local v2_view = View.new()
        v2_view:add(Collapsible.new({
            items = { { label = "Info", components = { TextDisplay.new({ content = "Body" }) } } },
        }))
        local reply_ctx = ComponentContext.new({
            id = "14",
            token = "tok14",
            data = { custom_id = "btn_v2", component_type = 2 },
        }, client)
        reply_ctx:respond(nil, { view = v2_view })
        assert.equals(32768, captured.data.flags)
    end)
end)
