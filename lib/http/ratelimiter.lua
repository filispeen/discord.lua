-- lib/http/ratelimiter.lua
-- Rate limiter for Discord API requests
--
-- Public Contract:
--   Bucket.new() -> bucket_table
--     Creates a new rate limit bucket with default Discord API limits.
--     Returns: bucket_table with rate_limit, time_remaining, reset_after fields
--
--   Bucket:consume() -> boolean
--     Attempts to consume a request from the bucket.
--     Returns: true if successful, false if rate limited
--
--   Bucket:update(headers) -> nil
--     Updates bucket state from HTTP response headers.
--     Reads X-RateLimit-Remaining, X-RateLimit-Reset-After, Retry-After
--
--   Bucket:isAvailable() -> boolean
--     Checks if a request can be made now.
--
--   Manager.new() -> manager_table
--     Creates a new rate limit manager.
--     Returns: manager_table with get_bucket, update_bucket, is_rate_limited methods
--
--   Manager:get_bucket(path) -> bucket_table
--     Gets or creates a bucket for a specific API path.
--
--   Manager:update_bucket(path, headers) -> nil
--     Updates a bucket with new rate limit headers.
--
--   Manager:is_rate_limited(path) -> boolean
--     Checks if a specific path is currently rate limited.
--
--   Manager:is_global_rate_limited() -> boolean
--     Checks if global rate limit is reached.

local uv = require("../core/luv_compat")

local function now_seconds()
    if uv and uv.gettimeofday then
        local sec, usec = uv.gettimeofday()
        if sec then
            return sec + (usec or 0) / 1000000
        end
    end
    return os.time()
end

-- Discord rate-limit bucket hashes (X-RateLimit-Bucket) identify a route
-- template, NOT a specific channel/guild/webhook resource. Combining the hash
-- with the route's major parameters prevents a rate limit in one channel or
-- guild from blocking unrelated channels or guilds that share the same hash.
local function extract_major_scope(path)
    if type(path) ~= "string" then
        return ""
    end
    local scopes = {}
    local webhook_id, webhook_token = path:match("/webhooks/([^/]+)/([^/]+)")
    if webhook_id and webhook_token then
        scopes[#scopes + 1] = "webhooks:" .. webhook_id .. ":" .. webhook_token
    else
        local wid = path:match("/webhooks/([^/]+)")
        if wid then
            scopes[#scopes + 1] = "webhooks:" .. wid
        end
    end
    local channel_id = path:match("/channels/([^/]+)")
    if channel_id then
        scopes[#scopes + 1] = "channels:" .. channel_id
    end
    local guild_id = path:match("/guilds/([^/]+)")
    if guild_id then
        scopes[#scopes + 1] = "guilds:" .. guild_id
    end
    local interaction_id, interaction_token = path:match("/interactions/([^/]+)/([^/]+)")
    if interaction_id and interaction_token then
        scopes[#scopes + 1] = "interactions:" .. interaction_id .. ":" .. interaction_token
    end
    return table.concat(scopes, "|")
end

local M = {}

-- Default Discord API rate limit settings
M.DEFAULTS = {
    rate_limit = 1,          -- requests per second (Discord uses per-second buckets)
    time_remaining = 1,      -- seconds until next request allowed
    reset_after = 1,         -- seconds until bucket resets
}

M.Bucket = {}
M.Bucket.__index = M.Bucket

-- Create a new rate limit bucket
function M.Bucket.new()
    local self = {}
    setmetatable(self, {
        __index = M.Bucket
    })

    -- State
    self.rate_limit = M.DEFAULTS.rate_limit
    self.time_remaining = M.DEFAULTS.time_remaining
    self.reset_after = M.DEFAULTS.reset_after
    self.remaining = M.DEFAULTS.rate_limit
    self.limit = M.DEFAULTS.rate_limit
    self.reset_at = 0
    self.expires_at = now_seconds() + 300

    return self
end

-- Check if a request can be made
function M.Bucket:isAvailable()
    if self.remaining == 0 and now_seconds() >= self.reset_at then
        self.remaining = self.limit
        self.time_remaining = 0
        self.reset_at = 0
    end
    return self.remaining > 0
end

-- Attempt to consume a request from the bucket
function M.Bucket:consume()
    self:isAvailable()
    if self.remaining > 0 then
        self.remaining = self.remaining - 1
        if self.remaining == 0 and self.reset_at == 0 then
            self.time_remaining = self.reset_after
            self.reset_at = now_seconds() + self.reset_after
        end
        return true
    end
    return false
end

-- Update bucket state from HTTP response headers
function M.Bucket:update(headers)
    if not headers then
        return
    end

    local raw_remaining = headers["x-ratelimit-remaining"] or headers["X-RateLimit-Remaining"]
    local raw_limit = headers["x-ratelimit-limit"] or headers["X-RateLimit-Limit"]
    local raw_reset_after = headers["x-ratelimit-reset-after"] or headers["X-RateLimit-Reset-After"]

    if raw_remaining == nil and raw_limit == nil and raw_reset_after == nil then
        self.remaining = self.limit
        self.time_remaining = 0
        self.reset_at = 0
        self.expires_at = now_seconds() + 300
        return
    end

    if raw_remaining ~= nil then
        self.remaining = tonumber(raw_remaining) or self.remaining
    end
    if raw_limit ~= nil then
        self.limit = tonumber(raw_limit) or self.limit
    end

    local reset = raw_reset_after ~= nil and tonumber(raw_reset_after) or nil
    if reset ~= nil then
        self.reset_after = reset
    else
        if self.remaining == 0 then
            self.reset_after = self.limit
        else
            self.reset_after = 1
        end
    end

    local now = now_seconds()
    if self.remaining == 0 then
        self.time_remaining = self.reset_after
        self.reset_at = now + self.reset_after
    else
        self.time_remaining = 0
        self.reset_at = 0
    end
    self.expires_at = now + math.max(300, (self.reset_after or 0) + 60)
end

-- Explicitly mark a bucket as backed off (e.g. after a per-route 429)
function M.Bucket:set_backoff(retry_after)
    local delay = tonumber(retry_after) or 0
    if delay <= 0 then
        return
    end
    local now = now_seconds()
    self.remaining = 0
    self.reset_after = delay
    self.time_remaining = delay
    self.reset_at = now + delay
    self.expires_at = now + math.max(300, delay + 60)
end

-- Check if we're rate limited (remaining == 0 and cooldown not elapsed)
function M.Bucket:isRateLimited()
    self:isAvailable()
    return self.remaining == 0 and self.time_remaining > 0
end

-- Get remaining seconds until rate limit resets
function M.Bucket:getRetryAfter()
    if self:isRateLimited() then
        if self.reset_at and self.reset_at > 0 then
            return math.max(0, self.reset_at - now_seconds())
        end
        return self.time_remaining
    end
    return 0
end

-- Rate limit manager for multiple API paths
M.Manager = {}
M.Manager.__index = M.Manager

-- Create a new rate limit manager
function M.Manager.new()
    local self = setmetatable({
        buckets = {},
        route_buckets = {},
        global_remaining = 50,
        global_limit = 50,
        global_reset = 0,
        global_time_remaining = 0,
    }, M.Manager)

    return self
end

-- Get or create a bucket for a specific path
function M.Manager:get_bucket(path)
    local now = now_seconds()
    for key, bucket in pairs(self.buckets) do
        if bucket.expires_at and bucket.expires_at < now then
            self.buckets[key] = nil
        end
    end
    local resolved = (self.route_buckets and self.route_buckets[path]) or path
    if not self.buckets[resolved] then
        self.buckets[resolved] = M.Bucket.new()
    end
    return self.buckets[resolved]
end

-- Update a bucket with new rate limit headers
function M.Manager:update_bucket(path, headers)
    local bucket_hash = headers and (headers["x-ratelimit-bucket"] or headers["X-RateLimit-Bucket"])
    if bucket_hash and bucket_hash ~= "" then
        self.route_buckets = self.route_buckets or {}
        local scope = extract_major_scope(path)
        local scoped_hash = scope ~= "" and (bucket_hash .. ":" .. scope) or bucket_hash
        self.route_buckets[path] = scoped_hash
    end
    self:get_bucket(path):update(headers)
end

function M.Manager:set_bucket_backoff(path, retry_after)
    self:get_bucket(path):set_backoff(retry_after)
end

-- Check if a path is rate limited
function M.Manager:is_rate_limited(path)
    local bucket = self:get_bucket(path)
    return bucket:isRateLimited()
end

function M.Manager:get_retry_after(path)
    return self:get_bucket(path):getRetryAfter()
end

function M.Manager:consume(path)
    return self:get_bucket(path):consume()
end

-- Check if globally rate limited
function M.Manager:is_global_rate_limited()
    if self.global_remaining == 0 and now_seconds() >= self.global_reset then
        self.global_remaining = self.global_limit
        self.global_time_remaining = 0
        self.global_reset = 0
    end
    return self.global_remaining == 0 and self.global_time_remaining > 0
end

-- Get global retry after
function M.Manager:get_global_retry_after()
    if self:is_global_rate_limited() then
        if self.global_reset and self.global_reset > 0 then
            return math.max(0, self.global_reset - now_seconds())
        end
        return self.global_time_remaining
    end
    return 0
end

-- Consume a global request (for global rate limit)
function M.Manager:consume_global()
    self:is_global_rate_limited()
    if self.global_remaining > 0 then
        self.global_remaining = self.global_remaining - 1
        if self.global_remaining == 0 then
            self.global_time_remaining = 1
            self.global_reset = now_seconds() + 1
        end
        return true
    end
    return false
end

-- Update global rate limit from headers.
-- Only applies Retry-After to the global limiter when the response is
-- explicitly scoped to the global rate limit (X-RateLimit-Global: true,
-- X-RateLimit-Scope: global, or explicit global remaining/limit headers).
-- Per-route and shared 429s also send Retry-After and must not pause all routes.
function M.Manager:update_global(headers)
    if not headers then
        return
    end
    local remaining = headers["x-ratelimit-global-remaining"] or headers["X-RateLimit-Global-Remaining"]
    local limit = headers["x-ratelimit-global-limit"] or headers["X-RateLimit-Global-Limit"]
    local is_global_header = headers["x-ratelimit-global"] or headers["X-RateLimit-Global"]
    local scope = headers["x-ratelimit-scope"] or headers["X-RateLimit-Scope"]
    local retry_after = headers["retry-after"] or headers["Retry-After"]

    if remaining then self.global_remaining = tonumber(remaining) end
    if limit then self.global_limit = tonumber(limit) end

    local is_global = (is_global_header ~= nil and tostring(is_global_header):lower() == "true")
        or (scope ~= nil and tostring(scope):lower() == "global")
        or (remaining ~= nil)
        or (limit ~= nil)

    if retry_after and is_global then
        self.global_time_remaining = tonumber(retry_after) or 0
        self.global_reset = now_seconds() + self.global_time_remaining
        if remaining == nil then
            self.global_remaining = 0
        end
    elseif remaining then
        self.global_time_remaining = 0
        self.global_reset = 0
    end
end

-- Get all buckets
function M.Manager:get_all_buckets()
    return self.buckets
end

-- Set global rate limit state (for manual control)
function M.Manager:set_global_remaining(remaining, limit, reset)
    self.global_remaining = remaining or self.global_remaining
    self.global_limit = limit or self.global_limit
    self.global_time_remaining = reset or 0
    self.global_reset = now_seconds() + self.global_time_remaining
end

return {
    Bucket = M.Bucket,
    Manager = M.Manager,
    DEFAULTS = M.DEFAULTS,
}
