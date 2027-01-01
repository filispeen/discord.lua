-- lib/cache/message_store.lua
-- Bounded message cache keyed by (channel_id, message_id) using a two-level
-- map and an O(1) doubly-linked FIFO eviction queue (no composite string keys).

local MessageStore = {}
MessageStore.__index = MessageStore

function MessageStore.new(max_entries)
    return setmetatable({
        max_entries = max_entries or 10000,
        by_channel = {},
        _nodes = {},
        _head = nil,
        _tail = nil,
        _count = 0,
    }, MessageStore)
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

function MessageStore:put(message)
    if not message or not message.channel_id or not message.id then
        return
    end
    if self.max_entries <= 0 then
        return
    end

    local channel_id = message.channel_id
    local message_id = message.id
    local existing_channel = self.by_channel[channel_id]
    if existing_channel ~= nil and existing_channel[message_id] ~= nil then
        existing_channel[message_id] = message
        return
    end

    while self._count >= self.max_entries and self._head ~= nil do
        local old = self._head
        unlink(self, old)
        local oc = old.channel_id
        local om = old.message_id
        local old_messages = self.by_channel[oc]
        local old_nodes = self._nodes[oc]
        if old_messages ~= nil then
            old_messages[om] = nil
            if next(old_messages) == nil then
                self.by_channel[oc] = nil
            end
        end
        if old_nodes ~= nil then
            old_nodes[om] = nil
            if next(old_nodes) == nil then
                self._nodes[oc] = nil
            end
        end
        self._count = self._count - 1
    end

    local channel_messages = self.by_channel[channel_id]
    if channel_messages == nil then
        channel_messages = {}
        self.by_channel[channel_id] = channel_messages
    end
    local channel_nodes = self._nodes[channel_id]
    if channel_nodes == nil then
        channel_nodes = {}
        self._nodes[channel_id] = channel_nodes
    end

    channel_messages[message_id] = message
    local node = { channel_id = channel_id, message_id = message_id }
    channel_nodes[message_id] = node
    append_tail(self, node)
    self._count = self._count + 1
end

function MessageStore:get(channel_id, message_id)
    if not channel_id or not message_id then
        return nil
    end
    local channel_messages = self.by_channel[channel_id]
    return channel_messages and channel_messages[message_id] or nil
end

function MessageStore:remove(channel_id, message_id)
    if not channel_id or not message_id then
        return
    end
    local channel_nodes = self._nodes[channel_id]
    local node = channel_nodes and channel_nodes[message_id]
    if node == nil then
        return
    end
    unlink(self, node)
    channel_nodes[message_id] = nil
    if next(channel_nodes) == nil then
        self._nodes[channel_id] = nil
    end
    local channel_messages = self.by_channel[channel_id]
    if channel_messages ~= nil then
        channel_messages[message_id] = nil
        if next(channel_messages) == nil then
            self.by_channel[channel_id] = nil
        end
    end
    self._count = self._count - 1
end

function MessageStore:remove_many(channel_id, message_ids)
    if not channel_id or not message_ids then
        return
    end
    for i = 1, #message_ids do
        self:remove(channel_id, message_ids[i])
    end
end

return MessageStore
