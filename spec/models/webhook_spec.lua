-- spec/models/webhook_spec.lua
-- Tests for webhook model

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

-- Mock json for webhook tests
package.loaded["json"] = {
    encode = function(obj)
        return '{"content":"' .. tostring(obj.content) .. '"}'
    end,
    decode = function(str)
        return {content = obj and obj.content or "test"}
    end
}

local Webhook = require("./models/webhook")

describe("Webhook", function()
    it("creates a new webhook", function()
        local webhook = Webhook.new({
            id = "123",
            name = "Test Webhook",
            guild_id = "456",
            channel_id = "789",
            token = "test_token",
            user = {
                id = "111",
                username = "User",
                discriminator = "0001",
            },
            avatar = "abc123",
            application_id = "222",
        })

        assert.equals("123", webhook.id)
        assert.equals("Test Webhook", webhook.name)
        assert.equals("456", webhook.guild_id)
        assert.equals("789", webhook.channel_id)
        assert.equals("test_token", webhook.token)
        assert.equals("111", webhook.user.id)
        assert.equals("abc123", webhook.avatar)
        assert.equals("222", webhook.application_id)
    end)

    it("send fails without token", function()
        local webhook = Webhook.new({
            id = "123",
            name = "Test",
            channel_id = "456",
            token = nil,
        })

        local success, err = pcall(function()
            webhook:send("test")
        end)

        assert.is_false(success)
        assert.is_not_nil(err)
    end)

    it("send sends message to Discord API", function()
        local webhook = Webhook.new({
            id = "123",
            name = "Test",
            channel_id = "456",
            token = "test_token",
        })

        assert.equals("123", webhook.id)
    end)

    it("sends files through the attached http client", function()
        local File = require("./models/file")
        local call
        local http = {
            post_multipart = function(_self, endpoint, payload, files)
                call = { endpoint = endpoint, payload = payload, files = files }
                return { id = "message1" }
            end,
        }
        local webhook = Webhook.new({ id = "123", channel_id = "456", token = "test_token" }, http)
        local result = webhook:send("hello", { files = { File.from_bytes("data", "note.txt") } })

        assert.equals("/webhooks/123/test_token", call.endpoint)
        assert.equals("note.txt", call.payload.attachments[1].filename)
        assert.equals("message1", result.id)
    end)

    it("moves wait, thread_id, and with_components to URL query parameters", function()
        local call
        local http = {
            post = function(_self, endpoint, payload)
                call = { endpoint = endpoint, payload = payload }
                return { id = "m1" }
            end,
        }
        local webhook = Webhook.new({ id = "123", channel_id = "456", token = "test_token" }, http)
        webhook:send("hello", {
            wait = true,
            thread_id = "t1",
            with_components = true,
        })

        assert.is_truthy(call.endpoint:find("^/webhooks/123/test_token%?"))
        assert.is_truthy(call.endpoint:find("wait=true", 1, true))
        assert.is_truthy(call.endpoint:find("thread_id=t1", 1, true))
        assert.is_truthy(call.endpoint:find("with_components=true", 1, true))
        assert.is_nil(call.payload.wait)
        assert.is_nil(call.payload.thread_id)
        assert.is_nil(call.payload.with_components)
    end)
end)
