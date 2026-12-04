-- spec/models/invite_spec.lua
-- Tests for invite model

-- Setup package path to find lib modules
require("spec_helper")

-- Mock luv before loading gateway modules
package.loaded["luv"] = {
    timer = {
        new = function()
            return {
                start = function() end,
                stop = function() end,
            }
        end
    },
    now = function() return 0 end
}

local Invite = require("./models/invite")

describe("Invite", function()
    it("creates a new invite", function()
        local invite = Invite.new({
            code = "abc123",
            guild = {
                id = "123",
                name = "Test Guild",
            },
            channel = {
                id = "456",
                name = "Test Channel",
            },
            inviter = {
                id = "789",
                username = "Inviter",
                discriminator = "0001",
            },
            max_age = 3600,
            max_uses = 10,
            temporary = true,
            created_at = "1234567890",
        })

        assert.equals("abc123", invite.code)
        assert.equals("123", invite.guild.id)
        assert.equals("456", invite.channel.id)
        assert.equals("789", invite.inviter.id)
        assert.equals(3600, invite.max_age)
        assert.equals(10, invite.max_uses)
        assert.is_true(invite.temporary)
        assert.equals("1234567890", invite.created_at)
    end)

    it("is_expired returns true after max_age", function()
        local now = os.time()
        local invite = Invite.new({
            code = "abc123",
            max_age = 1000, -- 1 second
            created_at = os.date("!%Y-%m-%dT%H:%M:%SZ", now - 1000), -- 1 second ago
        })

        assert.is_true(invite:is_expired())
    end)

    it("is_expired returns false before max_age", function()
        local now = os.time()
        local invite = Invite.new({
            code = "abc123",
            max_age = 1000,
            created_at = os.date("!%Y-%m-%dT%H:%M:%SZ", now + 1000000), -- 1 second in the future
        })

        assert.is_false(invite:is_expired())
    end)

    it("is_expired returns false when no max_age", function()
        local invite = Invite.new({
            code = "abc123",
            max_age = nil,
        })

        assert.is_false(invite:is_expired())
    end)

    it("is_full returns true when uses >= max_uses", function()
        local invite = Invite.new({
            code = "abc123",
            max_uses = 10,
            uses = 10,
        })

        assert.is_true(invite:is_full())
    end)

    it("is_full returns false when uses < max_uses", function()
        local invite = Invite.new({
            code = "abc123",
            max_uses = 10,
            uses = 5,
        })

        assert.is_false(invite:is_full())
    end)

    it("is_full returns false when no max_uses", function()
        local invite = Invite.new({
            code = "abc123",
            max_uses = nil,
            uses = 5,
        })

        assert.is_false(invite:is_full())
    end)

    describe("target_users", function()
        it("is nil when the invite has no target_users_file", function()
            local invite = Invite.new({ code = "abc123" })
            assert.is_nil(invite.target_users)
        end)

        it("as_user_ids parses a CSV of user ids", function()
            local invite = Invite.new({ code = "abc123", target_users_file = "111\n222\n333" })
            assert.same({ "111", "222", "333" }, invite.target_users:as_user_ids())
        end)

        it("as_user_ids skips blank lines", function()
            local invite = Invite.new({ code = "abc123", target_users_file = "111\n\n222\n" })
            assert.same({ "111", "222" }, invite.target_users:as_user_ids())
        end)
    end)

    describe("Invite:fetch_target_users_job_status", function()
        it("errors when no http client is attached", function()
            local invite = Invite.new({ code = "abc123" })
            assert.has_error(function()
                invite:fetch_target_users_job_status()
            end)
        end)

        it("GETs the target-users/job-status endpoint", function()
            local calls = {}
            local http = {
                get = function(_self, endpoint)
                    table.insert(calls, endpoint)
                    return { status = "completed" }
                end,
            }
            local invite = Invite.new({ code = "abc123" }, http)

            local status = invite:fetch_target_users_job_status()

            assert.equals(1, #calls)
            assert.equals("/invites/abc123/target-users/job-status", calls[1])
            assert.equals("completed", status.status)
        end)
    end)

    describe("Invite:edit_target_users", function()
        it("errors when no http client is attached", function()
            local invite = Invite.new({ code = "abc123" })
            assert.has_error(function()
                invite:edit_target_users({ target_users_file = "111" })
            end)
        end)

        it("requires opts.target_users_file", function()
            local http = { request = function() return "" end }
            local invite = Invite.new({ code = "abc123" }, http)
            assert.has_error(function()
                invite:edit_target_users({})
            end)
        end)

        it("PUTs multipart target_users_file to the target-users endpoint and handles 204", function()
            local calls = {}
            local http = {
                request = function(_self, method, endpoint, opts)
                    table.insert(calls, { method = method, endpoint = endpoint, opts = opts })
                    return ""
                end,
            }
            local invite = Invite.new({ code = "abc123" }, http)

            local updated = invite:edit_target_users({ target_users_file = "111\n222" })

            assert.equals(1, #calls)
            assert.equals("PUT", calls[1].method)
            assert.equals("/invites/abc123/target-users", calls[1].endpoint)
            assert.equals("target_users_file", calls[1].opts.files[1].name)
            assert.equals("111\n222", calls[1].opts.files[1].data)
            assert.same({ "111", "222" }, updated.target_users:as_user_ids())
        end)
    end)
end)
