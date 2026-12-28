require("spec_helper")

local Route = require("./http/route")

describe("Route parity endpoints", function()
    local function fake_http()
        local calls = {}
        local http = {}
        for _, method in ipairs({ "get", "post", "put", "patch", "delete" }) do
            http[method] = function(_self, endpoint, payload)
                calls[#calls + 1] = { method = method, endpoint = endpoint, payload = payload }
                return { threads = {}, id = "result" }
            end
        end
        return http, calls
    end

    it("uses the dedicated unauthenticated transport for interaction callbacks", function()
        local calls = {}
        local http = {
            post_interaction_callback = function(_self, id, token, payload, files)
                calls[#calls + 1] = { id = id, token = token, payload = payload, files = files }
                return "ok"
            end,
        }
        local route = Route.new(http)

        assert.equals("ok", route:create_interaction_response("i1", "token1", { type = 8 }))
        assert.equals(1, #calls)
        assert.equals("i1", calls[1].id)
        assert.equals("token1", calls[1].token)
        assert.equals(8, calls[1].payload.type)
    end)

    it("builds message, thread and webhook parity endpoints", function()
        local http, calls = fake_http()
        local route = Route.new(http)
        route:pin_message("c1", "m1")
        route:get_reaction_users("c1", "m1", "fire", { limit = 10, after = "u1" })
        route:get_active_threads("g1")
        route:get_archived_threads("c1", "private", { limit = 20 })
        route:get_archived_threads("c1", "joined_private", { before = "t1", limit = 20 })
        route:create_webhook("c1", { name = "hook" })
        route:follow_channel("c1", "c2")

        assert.equals("/channels/c1/messages/pins/m1", calls[1].endpoint)
        assert.is_truthy(calls[2].endpoint:find("/channels/c1/messages/m1/reactions/fire?", 1, true))
        assert.is_truthy(calls[2].endpoint:find("limit=10", 1, true))
        assert.is_truthy(calls[2].endpoint:find("after=u1", 1, true))
        assert.equals("/guilds/g1/threads/active", calls[3].endpoint)
        assert.equals("/channels/c1/threads/archived/private?limit=20", calls[4].endpoint)
        assert.is_truthy(calls[5].endpoint:find("/channels/c1/users/@me/threads/archived/private?", 1, true))
        assert.is_truthy(calls[5].endpoint:find("before=t1", 1, true))
        assert.is_truthy(calls[5].endpoint:find("limit=20", 1, true))
        assert.equals("/channels/c1/webhooks", calls[6].endpoint)
        assert.equals("/channels/c1/followers", calls[7].endpoint)
    end)

    it("builds original response and followup endpoints", function()
        local http, calls = fake_http()
        local route = Route.new(http)
        route:get_original_interaction_response("app", "token")
        route:create_followup_message("app", "token", { content = "hi" })
        route:edit_followup_message("app", "token", "m1", { content = "edit" })
        route:delete_followup_message("app", "token", "m1")

        assert.equals("/webhooks/app/token/messages/@original", calls[1].endpoint)
        assert.equals("/webhooks/app/token", calls[2].endpoint)
        assert.equals("/webhooks/app/token/messages/m1", calls[3].endpoint)
        assert.equals("/webhooks/app/token/messages/m1", calls[4].endpoint)
    end)

    it("builds application, commerce, onboarding and incident endpoints", function()
        local http, calls = fake_http()
        local route = Route.new(http)
        route:get_application_role_connection_metadata("app")
        route:update_application_role_connection_metadata("app", { { key = "level" } })
        route:get_entitlements("app", { sku_ids = { "s1", "s2" }, limit = 10 })
        route:get_entitlement("app", "e1")
        route:consume_entitlement("app", "e1")
        route:get_sku_subscriptions("s1", { user_id = "u1" })
        route:edit_onboarding("g1", { enabled = true })
        route:modify_guild_incident_actions("g1", { dms_disabled_until = nil })

        assert.equals("/applications/app/role-connections/metadata", calls[1].endpoint)
        assert.equals("/applications/app/role-connections/metadata", calls[2].endpoint)
        assert.is_truthy(calls[3].endpoint:find("/applications/app/entitlements?", 1, true))
        assert.is_truthy(calls[3].endpoint:find("sku_ids=s1,s2", 1, true))
        assert.equals("/applications/app/entitlements/e1", calls[4].endpoint)
        assert.equals("/applications/app/entitlements/e1/consume", calls[5].endpoint)
        assert.equals("/skus/s1/subscriptions?user_id=u1", calls[6].endpoint)
        assert.equals("/guilds/g1/onboarding", calls[7].endpoint)
        assert.equals("/guilds/g1/incident-actions", calls[8].endpoint)
    end)

    it("sends guild sticker creation as multipart form fields with a file part", function()
        local calls = {}
        local http = {
            request = function(_self, method, endpoint, opts)
                calls[#calls + 1] = { method = method, endpoint = endpoint, opts = opts }
                return { id = "st1" }
            end,
        }
        local route = Route.new(http)
        route:create_guild_sticker(
            "g1",
            { name = "wave", description = "hello", tags = "wave" },
            { { filename = "wave.png", content_type = "image/png", data = "PNG" } },
            "adding sticker"
        )

        assert.equals("POST", calls[1].method)
        assert.equals("/guilds/g1/stickers", calls[1].endpoint)
        assert.equals("wave", calls[1].opts.form_fields.name)
        assert.equals("hello", calls[1].opts.form_fields.description)
        assert.equals("wave", calls[1].opts.form_fields.tags)
        assert.equals("file", calls[1].opts.files[1].name)
        assert.equals("adding sticker", calls[1].opts.reason)
        assert.is_nil(calls[1].opts.body)
    end)

    it("uses Discord API v10 invite target-users routes and multipart uploads", function()
        local calls = {}
        local http = {
            get = function(_self, endpoint)
                calls[#calls + 1] = { method = "GET", endpoint = endpoint }
                return { status = 2 }
            end,
            request = function(_self, method, endpoint, opts)
                calls[#calls + 1] = { method = method, endpoint = endpoint, opts = opts }
                return ""
            end,
        }
        local route = Route.new(http)
        route:get_invite_target_users("abc")
        route:get_invite_target_users_job_status("abc")
        route:edit_invite_target_users("abc", { target_users_file = "111\n222" })
        route:create_channel_invite("c1", { max_age = 60, target_users_file = "111\n222" }, "vip")

        assert.equals("/invites/abc/target-users", calls[1].endpoint)
        assert.equals("/invites/abc/target-users/job-status", calls[2].endpoint)
        assert.equals("PUT", calls[3].method)
        assert.equals("/invites/abc/target-users", calls[3].endpoint)
        assert.equals("target_users_file", calls[3].opts.files[1].name)
        assert.equals("111\n222", calls[3].opts.files[1].data)
        assert.equals("POST", calls[4].method)
        assert.equals("/channels/c1/invites", calls[4].endpoint)
        assert.equals(60, calls[4].opts.body.max_age)
        assert.is_nil(calls[4].opts.body.target_users_file)
        assert.equals("target_users_file", calls[4].opts.files[1].name)
        assert.equals("vip", calls[4].opts.reason)
    end)

    it("supports bans pagination, widget reason, and attachment metadata on interaction webhooks", function()
        local File = require("./models/file")
        local calls = {}
        local http = {
            get = function(_self, endpoint)
                calls[#calls + 1] = { method = "GET", endpoint = endpoint }
                return {}
            end,
            patch = function(_self, endpoint, payload, opts)
                calls[#calls + 1] = { method = "PATCH", endpoint = endpoint, payload = payload, opts = opts }
                return {}
            end,
            post_multipart = function(_self, endpoint, payload, files)
                calls[#calls + 1] = { method = "POST", endpoint = endpoint, payload = payload, files = files }
                return {}
            end,
        }
        local route = Route.new(http)
        route:get_bans("g1", { limit = 50, after = "u1" })
        route:edit_widget("g1", { enabled = true }, "enable widget")
        route:create_followup_message("app", "tok", { content = "file" }, { File.from_bytes("x", "a.txt") })

        assert.is_truthy(calls[1].endpoint:find("/guilds/g1/bans?", 1, true))
        assert.is_truthy(calls[1].endpoint:find("limit=50", 1, true))
        assert.is_truthy(calls[1].endpoint:find("after=u1", 1, true))
        assert.equals("enable widget", calls[2].opts.reason)
        assert.equals("a.txt", calls[3].payload.attachments[1].filename)
    end)

    it("encodes guild message search with repeated keys, strict comma escaping, and no internal options", function()
        local http, calls = fake_http()
        local route = Route.new(http)

        route:search_guild_messages("g1", {
            content = "hello, world!",
            channel_id = { "c1", "c2", "c3" },
            author_id = "u1",
            has = { "link", "file" },
            pinned = true,
            include_nsfw = false,
            limit = 10,
            sort_by = "timestamp",
            sort_order = "desc",
            wait_for_index = true,
            max_index_retries = 5,
        })

        local ep = calls[1].endpoint
        assert.is_truthy(ep:find("^/guilds/g1/messages/search%?"))
        assert.is_truthy(ep:find("channel_id=c1&channel_id=c2&channel_id=c3", 1, true))
        assert.is_truthy(ep:find("author_id=u1", 1, true))
        assert.is_truthy(ep:find("has=link&has=file", 1, true))
        assert.is_truthy(ep:find("content=hello%%2C%%20world%%21", 1, false) or ep:find("content=hello%2C%20world%21", 1, true))
        assert.is_truthy(ep:find("pinned=true", 1, true))
        assert.is_truthy(ep:find("include_nsfw=false", 1, true))
        assert.is_truthy(ep:find("limit=10", 1, true))
        assert.is_nil(ep:find("wait_for_index", 1, true))
        assert.is_nil(ep:find("max_index_retries", 1, true))

        -- Verify get_entitlements still uses comma-delimited sku_ids
        route:get_entitlements("app1", { sku_ids = { "s1", "s2" } })
        assert.equals("/applications/app1/entitlements?sku_ids=s1,s2", calls[2].endpoint)
    end)
end)
