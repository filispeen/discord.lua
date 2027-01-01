-- lib/cache/store.lua
-- O(1) bounded LRU / FIFO Cache Store backed by a doubly-linked list
-- using parallel tables (no wrapper table per entry).

local function create_cache(max_entries, opts)
    local use_lru = not (opts and opts.lru == false)
    local entries = {}
    local prev_key = {}
    local next_key = {}
    local head = nil
    local tail = nil
    local count = 0

    local cache = {
        max_entries = max_entries or 100,
        entries = entries,
    }

    local function unlink(key)
        local p = prev_key[key]
        local n = next_key[key]
        if p ~= nil then
            next_key[p] = n
        else
            head = n
        end
        if n ~= nil then
            prev_key[n] = p
        else
            tail = p
        end
        prev_key[key] = nil
        next_key[key] = nil
    end

    local function append_tail(key)
        prev_key[key] = tail
        next_key[key] = nil
        if tail ~= nil then
            next_key[tail] = key
        else
            head = key
        end
        tail = key
    end

    function cache.size()
        return count
    end

    function cache.get(key)
        local val = entries[key]
        if val == nil then
            return nil
        end
        if use_lru and key ~= tail then
            unlink(key)
            append_tail(key)
        end
        return val
    end

    function cache.put(key, value)
        if value == nil then
            cache.remove(key)
            return
        end
        if entries[key] ~= nil then
            entries[key] = value
            if use_lru and key ~= tail then
                unlink(key)
                append_tail(key)
            end
            return
        end
        if cache.max_entries <= 0 then
            return
        end
        while count >= cache.max_entries and head ~= nil do
            local old_key = head
            unlink(old_key)
            entries[old_key] = nil
            count = count - 1
        end
        entries[key] = value
        append_tail(key)
        count = count + 1
    end

    function cache.remove(key)
        if entries[key] == nil then
            return false
        end
        unlink(key)
        entries[key] = nil
        count = count - 1
        return true
    end

    function cache.clear()
        entries = {}
        prev_key = {}
        next_key = {}
        head = nil
        tail = nil
        count = 0
        cache.entries = entries
    end

    function cache.is_full()
        return count >= cache.max_entries
    end

    function cache.has(key)
        return entries[key] ~= nil
    end

    return cache
end

return create_cache