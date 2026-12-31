-- lib/cache/role_store.lua
-- Tracks guild roles, built from GUILD_CREATE's initial role list and
-- GUILD_ROLE_CREATE/UPDATE/DELETE gateway dispatch events.
-- Uses a two-level map (by_guild[guild_id][role_id] = data) with an O(1)
-- doubly-linked FIFO eviction queue and zero composite string keys.

local RoleStore = {}
RoleStore.__index = RoleStore

function RoleStore.new(max_entries)
    return setmetatable({
        max_entries = max_entries or 10000,
        by_guild = {},
        _nodes = {},
        _head = nil,
        _tail = nil,
        _count = 0,
    }, RoleStore)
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

function RoleStore:put(guild_id, data)
    if not guild_id or not data or not data.id then
        return
    end
    if self.max_entries <= 0 then
        return
    end

    local role_id = data.id
    local existing_guild = self.by_guild[guild_id]
    if existing_guild ~= nil and existing_guild[role_id] ~= nil then
        existing_guild[role_id] = data
        return
    end

    while self._count >= self.max_entries and self._head ~= nil do
        local old = self._head
        unlink(self, old)
        local og = old.guild_id
        local orid = old.role_id
        local old_roles = self.by_guild[og]
        local old_nodes = self._nodes[og]
        if old_roles ~= nil then
            old_roles[orid] = nil
            if next(old_roles) == nil then
                self.by_guild[og] = nil
            end
        end
        if old_nodes ~= nil then
            old_nodes[orid] = nil
            if next(old_nodes) == nil then
                self._nodes[og] = nil
            end
        end
        self._count = self._count - 1
    end

    local guild_roles = self.by_guild[guild_id]
    if guild_roles == nil then
        guild_roles = {}
        self.by_guild[guild_id] = guild_roles
    end
    local guild_nodes = self._nodes[guild_id]
    if guild_nodes == nil then
        guild_nodes = {}
        self._nodes[guild_id] = guild_nodes
    end

    guild_roles[role_id] = data
    local node = { guild_id = guild_id, role_id = role_id }
    guild_nodes[role_id] = node
    append_tail(self, node)
    self._count = self._count + 1
end

function RoleStore:put_many(guild_id, roles)
    if not guild_id or not roles then
        return
    end
    for i = 1, #roles do
        self:put(guild_id, roles[i])
    end
end

function RoleStore:get(guild_id, role_id)
    if not guild_id or not role_id then
        return nil
    end
    local guild_roles = self.by_guild[guild_id]
    return guild_roles and guild_roles[role_id] or nil
end

function RoleStore:remove(guild_id, role_id)
    if not guild_id or not role_id then
        return
    end
    local guild_nodes = self._nodes[guild_id]
    local node = guild_nodes and guild_nodes[role_id]
    if node == nil then
        return
    end
    unlink(self, node)
    guild_nodes[role_id] = nil
    if next(guild_nodes) == nil then
        self._nodes[guild_id] = nil
    end
    local guild_roles = self.by_guild[guild_id]
    if guild_roles ~= nil then
        guild_roles[role_id] = nil
        if next(guild_roles) == nil then
            self.by_guild[guild_id] = nil
        end
    end
    self._count = self._count - 1
end

function RoleStore:get_all(guild_id)
    local result = {}
    local guild_roles = self.by_guild[guild_id]
    if not guild_roles then
        return result
    end
    local n = 0
    for _, role in pairs(guild_roles) do
        n = n + 1
        result[n] = role
    end
    return result
end

function RoleStore:remove_guild(guild_id)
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

return RoleStore
