-- lib/cache/member_store.lua
-- Tracks guild members, built from GUILD_CREATE's initial member list,
-- GUILD_MEMBERS_CHUNK, and GUILD_MEMBER_ADD/UPDATE/REMOVE gateway
-- dispatch events.
-- Uses a two-level map (by_guild[guild_id][user_id] = data) with an O(1)
-- doubly-linked FIFO eviction queue and zero composite string keys.

local MemberStore = {}
MemberStore.__index = MemberStore

function MemberStore.new(max_entries)
    return setmetatable({
        max_entries = max_entries or 10000,
        by_guild = {},
        _nodes = {},
        _head = nil,
        _tail = nil,
        _count = 0,
    }, MemberStore)
end

local function unlink(self, node)
    local p = node.prev
    local n = node.next
    if p ~= nil then
        p.next = n
    else
        self._head = n
    end
    if n ~= nil then
        n.prev = p
    else
        self._tail = p
    end
    node.prev = nil
    node.next = nil
end

local function append_tail(self, node)
    local tail = self._tail
    node.prev = tail
    node.next = nil
    if tail ~= nil then
        tail.next = node
    else
        self._head = node
    end
    self._tail = node
end

function MemberStore:put(guild_id, data)
    if not guild_id or not data or not data.user or not data.user.id then
        return
    end
    if self.max_entries <= 0 then
        return
    end

    local user_id = data.user.id
    local existing_guild = self.by_guild[guild_id]
    if existing_guild ~= nil and existing_guild[user_id] ~= nil then
        existing_guild[user_id] = data
        return
    end

    while self._count >= self.max_entries and self._head ~= nil do
        local old = self._head
        unlink(self, old)
        local og = old.guild_id
        local ou = old.user_id
        local old_members = self.by_guild[og]
        local old_nodes = self._nodes[og]
        if old_members ~= nil then
            old_members[ou] = nil
            if next(old_members) == nil then
                self.by_guild[og] = nil
            end
        end
        if old_nodes ~= nil then
            old_nodes[ou] = nil
            if next(old_nodes) == nil then
                self._nodes[og] = nil
            end
        end
        self._count = self._count - 1
    end

    local guild_members = self.by_guild[guild_id]
    if guild_members == nil then
        guild_members = {}
        self.by_guild[guild_id] = guild_members
    end
    local guild_nodes = self._nodes[guild_id]
    if guild_nodes == nil then
        guild_nodes = {}
        self._nodes[guild_id] = guild_nodes
    end

    guild_members[user_id] = data
    local node = { guild_id = guild_id, user_id = user_id }
    guild_nodes[user_id] = node
    append_tail(self, node)
    self._count = self._count + 1
end

function MemberStore:put_many(guild_id, members)
    if not guild_id or not members then
        return
    end
    for i = 1, #members do
        self:put(guild_id, members[i])
    end
end

function MemberStore:get(guild_id, user_id)
    if not guild_id or not user_id then
        return nil
    end
    local guild_members = self.by_guild[guild_id]
    return guild_members and guild_members[user_id] or nil
end

function MemberStore:remove(guild_id, user_id)
    if not guild_id or not user_id then
        return
    end
    local guild_nodes = self._nodes[guild_id]
    local node = guild_nodes and guild_nodes[user_id]
    if node == nil then
        return
    end
    unlink(self, node)
    guild_nodes[user_id] = nil
    if next(guild_nodes) == nil then
        self._nodes[guild_id] = nil
    end
    local guild_members = self.by_guild[guild_id]
    if guild_members ~= nil then
        guild_members[user_id] = nil
        if next(guild_members) == nil then
            self.by_guild[guild_id] = nil
        end
    end
    self._count = self._count - 1
end

function MemberStore:get_all(guild_id)
    local result = {}
    local guild_members = self.by_guild[guild_id]
    if not guild_members then
        return result
    end
    local n = 0
    for _, member in pairs(guild_members) do
        n = n + 1
        result[n] = member
    end
    return result
end

function MemberStore:remove_guild(guild_id)
    if not guild_id then
        return
    end
    local guild_nodes = self._nodes[guild_id]
    if guild_nodes ~= nil then
        for _, node in pairs(guild_nodes) do
            unlink(self, node)
            self._count = self._count - 1
        end
        self._nodes[guild_id] = nil
    end
    self.by_guild[guild_id] = nil
end

return MemberStore
