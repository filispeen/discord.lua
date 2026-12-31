require("spec_helper")

local MessageStore = require("./cache/message_store")

describe("MessageStore", function()
    it("stores messages by channel and message id", function()
        local store = MessageStore.new()
        local message = { channel_id = "channel1", id = "message1" }
        store:put(message)

        assert.equals(message, store:get("channel1", "message1"))
    end)

    it("keeps equal message ids from separate channels", function()
        local store = MessageStore.new()
        local first = { channel_id = "channel1", id = "message1" }
        local second = { channel_id = "channel2", id = "message1" }
        store:put(first)
        store:put(second)

        assert.equals(first, store:get("channel1", "message1"))
        assert.equals(second, store:get("channel2", "message1"))
    end)

    it("removes one or many messages", function()
        local store = MessageStore.new()
        store:put({ channel_id = "channel1", id = "message1" })
        store:put({ channel_id = "channel1", id = "message2" })
        store:put({ channel_id = "channel1", id = "message3" })

        store:remove("channel1", "message1")
        store:remove_many("channel1", { "message2", "message3" })

        assert.is_nil(store:get("channel1", "message1"))
        assert.is_nil(store:get("channel1", "message2"))
        assert.is_nil(store:get("channel1", "message3"))
    end)

    it("is bounded", function()
        local store = MessageStore.new(1)
        store:put({ channel_id = "channel1", id = "message1" })
        store:put({ channel_id = "channel1", id = "message2" })

        assert.is_nil(store:get("channel1", "message1"))
        assert.is_not_nil(store:get("channel1", "message2"))
    end)

    it("overwrites without premature eviction and bounds across channels", function()
        local store = MessageStore.new(2)
        local m1 = { channel_id = "c1", id = "m1", content = "old" }
        local m1_new = { channel_id = "c1", id = "m1", content = "new" }
        local m2 = { channel_id = "c2", id = "m2", content = "two" }
        local m3 = { channel_id = "c3", id = "m3", content = "three" }

        store:put(m1)
        store:put(m2)
        store:put(m1_new)
        assert.equals("new", store:get("c1", "m1").content)
        assert.equals(m2, store:get("c2", "m2"))

        store:put(m3)
        assert.is_nil(store:get("c1", "m1"))
        assert.is_nil(store.by_channel["c1"])
        assert.equals(m2, store:get("c2", "m2"))
        assert.equals(m3, store:get("c3", "m3"))

        store:remove("c2", "m2")
        assert.is_nil(store.by_channel["c2"])
        store:put(m1)
        assert.equals(m1, store:get("c1", "m1"))
        assert.equals(m3, store:get("c3", "m3"))
    end)
end)
