-- spec/cache/store_spec.lua
-- Tests for cache store

require("spec_helper")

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

local Cache = require("./lib/cache/store")

describe("Cache Store", function()
    it("creates a new cache", function()
        local cache = Cache(10)
        assert.equals(10, cache.max_entries)
        assert.equals(0, cache.size())
        assert.is_false(cache.is_full())
    end)

    it("adds entries", function()
        local cache = Cache(10)
        cache.put("key1", "value1")
        cache.put("key2", "value2")

        assert.equals(2, cache.size())
        assert.equals("value1", cache.get("key1"))
        assert.equals("value2", cache.get("key2"))
    end)

    it("evicts oldest entries when full", function()
        local cache = Cache(2)
        cache.put("key1", "value1")
        cache.put("key2", "value2")
        cache.put("key3", "value3")

        assert.equals(2, cache.size())
        assert.is_nil(cache.get("key1"))
        assert.equals("value2", cache.get("key2"))
        assert.equals("value3", cache.get("key3"))
    end)

    it("updates position on get", function()
        local cache = Cache(2)
        cache.put("key1", "value1")
        cache.put("key2", "value2")
        cache.put("key3", "value3")

        cache.get("key2")
        cache.put("key4", "value4")

        assert.equals(2, cache.size())
        assert.is_nil(cache.get("key1"))
        assert.equals("value2", cache.get("key2"))
        assert.equals("value4", cache.get("key4"))
    end)

    it("removes entries", function()
        local cache = Cache(10)
        cache.put("key1", "value1")
        cache.put("key2", "value2")

        cache.remove("key1")

        assert.equals(1, cache.size())
        assert.is_nil(cache.get("key1"))
        assert.equals("value2", cache.get("key2"))
    end)

    it("clears all entries", function()
        local cache = Cache(10)
        cache.put("key1", "value1")
        cache.put("key2", "value2")

        cache.clear()

        assert.equals(0, cache.size())
        assert.is_nil(cache.get("key1"))
        assert.is_nil(cache.get("key2"))
    end)

    it("has method works", function()
        local cache = Cache(10)
        cache.put("key1", "value1")

        assert.is_true(cache.has("key1"))
        assert.is_false(cache.has("key2"))
    end)

    it("supports FIFO mode when lru is false", function()
        local cache = Cache(2, { lru = false })
        cache.put("key1", "value1")
        cache.put("key2", "value2")

        assert.equals("value1", cache.get("key1"))
        cache.put("key3", "value3")

        assert.equals(2, cache.size())
        assert.is_nil(cache.get("key1"))
        assert.equals("value2", cache.get("key2"))
        assert.equals("value3", cache.get("key3"))
    end)

    it("handles single-item LRU, updates without double counting, and clear/re-insert", function()
        local cache = Cache(1)
        cache.put("a", 1)
        assert.equals(1, cache.get("a"))
        cache.put("a", 2)
        assert.equals(1, cache.size())
        assert.equals(2, cache.get("a"))
        cache.put("b", 3)
        assert.equals(1, cache.size())
        assert.is_nil(cache.get("a"))
        assert.equals(3, cache.get("b"))
        assert.is_true(cache.remove("b"))
        assert.is_false(cache.remove("b"))
        assert.equals(0, cache.size())

        cache.put("c", 4)
        cache.clear()
        assert.equals(0, cache.size())
        assert.is_nil(cache.entries["c"])
        cache.put("d", 5)
        assert.equals(1, cache.size())
        assert.equals(5, cache.get("d"))
    end)

    it("handles boolean false values/keys, nil removal, and max_entries<=0", function()
        local cache = Cache(2)
        cache.put(false, false)
        assert.is_true(cache.has(false))
        assert.equals(false, cache.get(false))
        cache.put(false, nil)
        assert.is_false(cache.has(false))
        assert.equals(0, cache.size())

        local disabled = Cache(0)
        disabled.put("x", 1)
        assert.equals(0, disabled.size())
        assert.is_nil(disabled.get("x"))
    end)
end)