-- spec/cache/member_store_spec.lua
-- Tests for MemberStore two-level map and FIFO eviction.

require("spec_helper")

local MemberStore = require("./cache/member_store")

describe("MemberStore", function()
    it("stores and retrieves members per guild without colliding", function()
        local store = MemberStore.new()
        local m1 = { user = { id = "u1" }, nick = "Alice" }
        local m2 = { user = { id = "u1" }, nick = "AliceG2" }

        store:put("g1", m1)
        store:put("g2", m2)

        assert.equals(m1, store:get("g1", "u1"))
        assert.equals(m2, store:get("g2", "u1"))
        assert.is_nil(store:get("g1", "missing"))
    end)

    it("supports put_many, get_all, remove, and remove_guild", function()
        local store = MemberStore.new()
        store:put_many("g1", {
            { user = { id = "u1" } },
            { user = { id = "u2" } },
        })
        store:put("g2", { user = { id = "u3" } })

        assert.equals(2, #store:get_all("g1"))
        store:remove("g1", "u1")
        assert.is_nil(store:get("g1", "u1"))
        assert.is_not_nil(store:get("g1", "u2"))

        store:remove_guild("g1")
        assert.is_nil(store.by_guild["g1"])
        assert.equals(0, #store:get_all("g1"))
        assert.is_not_nil(store:get("g2", "u3"))
    end)

    it("evicts oldest entries in FIFO order and overwrites without double counting", function()
        local store = MemberStore.new(2)
        local m1 = { user = { id = "u1" }, nick = "one" }
        local m1_updated = { user = { id = "u1" }, nick = "one-updated" }
        local m2 = { user = { id = "u2" }, nick = "two" }
        local m3 = { user = { id = "u3" }, nick = "three" }

        store:put("g1", m1)
        store:put("g1", m2)
        store:put("g1", m1_updated)
        assert.equals("one-updated", store:get("g1", "u1").nick)
        assert.equals(m2, store:get("g1", "u2"))

        store:put("g2", m3)
        assert.is_nil(store:get("g1", "u1"))
        assert.equals(m2, store:get("g1", "u2"))
        assert.equals(m3, store:get("g2", "u3"))
    end)

    it("handles same-guild eviction, max_entries<=0, and remove_guild(nil)", function()
        local single = MemberStore.new(1)
        single:put("g1", { user = { id = "u1" } })
        local second = { user = { id = "u2" } }
        single:put("g1", second)
        assert.is_nil(single:get("g1", "u1"))
        assert.equals(second, single:get("g1", "u2"))
        single:remove_guild(nil)
        assert.equals(second, single:get("g1", "u2"))

        local disabled = MemberStore.new(0)
        disabled:put("g1", { user = { id = "u1" } })
        assert.is_nil(disabled:get("g1", "u1"))
    end)
end)
