-- lib/http/client.lua
-- HTTP client for Discord REST API with rate limiting
--
-- Public Contract:
--   Client.new(token, ratelimiter) -> client_table
--     Creates a new HTTP client.
--     token: string - Discord bot token
--     ratelimiter: table - rate limiter manager (from ratelimiter.lua)
--     Returns: client_table with :request, :get, :post, :put, :patch, :delete methods
--
--   Client:request(method, endpoint, options) -> response
--     Makes an HTTP request to Discord API.
--     method: "GET" | "POST" | "PUT" | "PATCH" | "DELETE"
--     endpoint: string - API endpoint (e.g., "/users/@me")
--     options: table - optional headers, body, files, form_fields, reason, auth
--     Returns: response table or throws HTTPException
--
--   Client:get(endpoint, options) -> response
--   Client:post(endpoint, body, options) -> response
--   Client:put(endpoint, body, options) -> response
--   Client:patch(endpoint, body, options) -> response
--   Client:delete(endpoint, options) -> response
--   Client:post_multipart(endpoint, payload, files, options) -> response
--   Client:patch_multipart(endpoint, payload, files, options) -> response
--   Client:put_multipart(endpoint, payload, files, options) -> response
--   Client:post_interaction_callback(interaction_id, interaction_token, payload, files, options) -> response

local class = require("../core/class")
local errors = require("../core/errors")
local json = require("../core/json_compat")
local uv = require("../core/luv_compat")
local transport = require("./transport")

local DEFAULT_USER_AGENT = "DiscordBot (https://github.com/filispeen/discord.lua, 1.0)"
local MAX_RETRIES = 3
local MAJOR_KINDS = { "channels", "guilds", "webhooks" }

-- HTTP client class
local Client = class("Client")

local function normalized_headers(response_headers)
    local headers = {}
    for key, value in pairs(response_headers or {}) do
        if type(key) == "number" and type(value) == "table" then
            headers[tostring(value[1]):lower()] = value[2]
        elseif type(key) == "string" then
            headers[key:lower()] = value
        end
    end
    return headers
end

-- Discord rate limits are scoped per route plus major parameters:
-- channel_id, guild_id, webhook_id, and webhook_token.
local function bucket_key(method, endpoint)
    local qpos = endpoint:find("?", 1, true)
    local path = qpos and endpoint:sub(1, qpos - 1) or endpoint
    local upper = method:upper()

    -- Fast paths for the highest-volume Discord REST routes (zero closure/table allocs).
    local ch_id = path:match("^/channels/(%d+)/messages$")
    if ch_id then
        return upper .. ":/channels/" .. ch_id .. "/messages"
    end
    local ch_id2 = path:match("^/channels/(%d+)/messages/%d+$")
    if ch_id2 then
        return upper .. ":/channels/" .. ch_id2 .. "/messages/:id"
    end

    local majors = {}
    local route = path
    route = route:gsub("/webhooks/([^/]+)/([^/]+)", function(id, token)
        majors[#majors + 1] = id
        local id_tag = ":major" .. #majors
        majors[#majors + 1] = token
        local token_tag = ":major" .. #majors
        return "/webhooks/" .. id_tag .. "/" .. token_tag
    end)
    for i = 1, #MAJOR_KINDS do
        local kind = MAJOR_KINDS[i]
        route = route:gsub("/" .. kind .. "/([^/]+)", function(id)
            if id:match("^:major%d+$") then
                return "/" .. kind .. "/" .. id
            end
            majors[#majors + 1] = id
            return "/" .. kind .. "/:major" .. #majors
        end)
    end
    route = route:gsub("/%d+", "/:id")
    if #majors > 0 then
        route = route:gsub(":major(%d+)", function(index)
            return majors[tonumber(index)]
        end)
    end
    return upper .. ":" .. route
end

local function encode_component(value, path)
    local safe = path and "[^%w%-%._~%%:@]" or "[^%w%-%._~%%]"
    return (tostring(value):gsub(safe, function(char)
        return string.format("%%%02X", string.byte(char))
    end))
end

local function encode_header_value(value)
    return (tostring(value):gsub("[^%w%-%._~]", function(char)
        return string.format("%%%02X", string.byte(char))
    end))
end

local function encode_endpoint(endpoint)
    -- Fast path for clean ASCII paths with no query string.
    if not endpoint:find("[^%w%-%._~%%:@/]") then
        return endpoint
    end
    local path, query = endpoint:match("^([^?]*)%??(.*)$")
    local encoded_path = {}
    for segment in (path .. "/"):gmatch("(.-)/") do
        encoded_path[#encoded_path + 1] = encode_component(segment, true)
    end
    if query == "" then return table.concat(encoded_path, "/") end
    local pairs_list = {}
    local idx = 0
    for pair in query:gmatch("[^&]+") do
        idx = idx + 1
        local key, value = pair:match("^([^=]*)=?(.*)$")
        pairs_list[#pairs_list + 1] = { key = key, value = value, idx = idx }
    end
    table.sort(pairs_list, function(a, b)
        if a.key == b.key then
            return a.idx < b.idx
        end
        return a.key < b.key
    end)
    local encoded_query = {}
    for _, pair in ipairs(pairs_list) do
        encoded_query[#encoded_query + 1] = encode_component(pair.key) .. "=" .. encode_component(pair.value)
    end
    return table.concat(encoded_path, "/") .. "?" .. table.concat(encoded_query, "&")
end

local function sleep(seconds)
    if seconds <= 0 then return end
    local thread = coroutine.running()
    if not thread then error("Rate limit wait requires a coroutine", 0) end
    local timer = uv.new_timer()
    timer:start(math.ceil(seconds * 1000), 0, function()
        timer:close()
        if coroutine.status(thread) == "suspended" then coroutine.resume(thread) end
    end)
    coroutine.yield()
end

-- Uses an injected mock coro-http (e.g. from unit tests) when present;
-- otherwise delegates directly to the TCP_NODELAY transport.
local function resolve_http()
    local injected = package.loaded["coro-http"]
    if type(injected) == "table" and not (injected.createServer and injected.saveConnection and injected.getConnection and injected.parseUrl) then
        return injected
    end
    return transport
end

-- Create a new HTTP client
function Client.new(token, ratelimiter)
    return setmetatable({
        token = token,
        ratelimiter = ratelimiter or {},
        base_url = "https://discord.com/api/v10",
        headers = {
            ["Authorization"] = "Bot " .. token,
            ["User-Agent"] = DEFAULT_USER_AGENT,
        },
        _sleep = sleep,
    }, Client)
end

-- Helper: parse JSON response
function Client.parse_json(_self, response)
    local success, result = pcall(json.decode, response)
    if not success then
        error("Failed to parse JSON: " .. response, 0)
    end
    return result
end

-- Helper: throw appropriate error based on response
function Client.throw_error(_self, status, data)
    if status == 401 then
        error(errors.HTTPException.new("Unauthorized: invalid or expired bot token", status, data), 0)
    elseif status == 429 then
        local retry_after = data and data.retry_after or 0
        error(errors.RateLimited.new("Rate limited by Discord", retry_after), 0)
    elseif status == 404 then
        error(errors.NotFound.new(data and data.message or "Resource not found", data and data.id, data), 0)
    elseif status == 403 then
        error(errors.Forbidden.new(data and data.message or "Permission denied", data), 0)
    elseif status >= 500 then
        error(errors.HTTPException.new("Internal server error", status, data), 0)
    else
        error(errors.HTTPException.new("HTTP error: " .. status, status, data), 0)
    end
end

-- Generic request method
function Client:request(method, endpoint, options)
    local request_body = nil
    local content_type = nil
    local custom_headers = options and options.headers
    local disable_auth = options and options.auth == false
    local reason = options and options.reason

    -- Add body if provided; avoid sending Content-Type on bodyless requests.
    if options and options.form_fields ~= nil then
        local Multipart = require("./multipart")
        request_body, content_type = Multipart.build_form(
            options.form_fields,
            options.files,
            options.body
        )
    elseif options and options.files then
        local Multipart = require("./multipart")
        request_body, content_type = Multipart.build(options.body or {}, options.files)
    elseif options and options.body ~= nil then
        if type(options.body) == "table" then
            request_body = json.encode(options.body)
            content_type = "application/json"
        else
            request_body = tostring(options.body)
        end
    end

    -- Build header_list directly when no overrides are present.
    local header_list
    if not custom_headers and not disable_auth and not reason then
        header_list = {}
        local n = 0
        local has_ct = false
        for k, v in pairs(self.headers) do
            if content_type ~= nil and k:lower() == "content-type" then
                has_ct = true
            end
            n = n + 1
            header_list[n] = { k, v }
        end
        if content_type ~= nil and not has_ct then
            n = n + 1
            header_list[n] = { "Content-Type", content_type }
        end
    else
        local headers = {}
        for k, v in pairs(self.headers) do
            headers[k] = v
        end
        if disable_auth then
            headers["Authorization"] = nil
        end
        if custom_headers then
            for k, v in pairs(custom_headers) do
                headers[k] = v
            end
        end
        -- Discord requires X-Audit-Log-Reason to be URL-encoded UTF-8.
        if reason then
            headers["X-Audit-Log-Reason"] = encode_header_value(reason)
        end
        if content_type ~= nil then
            if options.form_fields ~= nil or options.files then
                headers["Content-Type"] = content_type
            else
                headers["Content-Type"] = headers["Content-Type"] or content_type
            end
        end
        header_list = {}
        local n = 0
        for k, v in pairs(headers) do
            n = n + 1
            header_list[n] = { k, v }
        end
    end

    -- Build URL
    endpoint = encode_endpoint(endpoint)
    local url = self.base_url .. endpoint

    local rate_key = bucket_key(method, endpoint)
    local http = resolve_http()
    local sleep_fn = self._sleep or sleep
    local rl = self.ratelimiter
    local has_acquire = rl and rl.acquire ~= nil
    local rate_limit_attempts = 0
    local retry_attempts = 0
    while true do
        if has_acquire then
            while true do
                local acquired, wait = rl:acquire(rate_key)
                if acquired then
                    break
                end
                sleep_fn(wait)
            end
        elseif rl and rl.is_rate_limited then
            while true do
                local wait = math.max(
                    rl.get_retry_after and rl:get_retry_after(rate_key) or 0,
                    rl.get_global_retry_after and rl:get_global_retry_after() or 0
                )
                if wait > 0 then
                    sleep_fn(wait)
                else
                    local bucket_blocked = rl:is_rate_limited(rate_key)
                    local global_blocked = rl.is_global_rate_limited and rl:is_global_rate_limited()
                    if not bucket_blocked and not global_blocked then
                        local ok_bucket = (not rl.consume) or (rl:consume(rate_key) ~= false)
                        local ok_global = ok_bucket and ((not rl.consume_global) or (rl:consume_global() ~= false))
                        if ok_bucket and ok_global then
                            break
                        end
                    end
                    sleep_fn(0.05)
                end
            end
        end

        local ok, res, response_body = pcall(http.request, method, url, header_list, request_body)
        if not ok then
            retry_attempts = retry_attempts + 1
            if retry_attempts <= MAX_RETRIES then
                sleep_fn(2 ^ (retry_attempts - 1))
            else
                error(errors.HTTPException.new("Request failed: " .. tostring(res), 0), 0)
            end
        else
            local response_headers = normalized_headers(res)
            if rl then
                if rl.update_bucket then rl:update_bucket(rate_key, response_headers) end
                if rl.update_global then rl:update_global(response_headers) end
            end

            if res.code == 429 then
                local _, data = pcall(json.decode, response_body or "")
                data = type(data) == "table" and data or {}
                local retry_after = tonumber(data.retry_after or response_headers["retry-after"] or 0) or 0
                local scope = tostring(response_headers["x-ratelimit-scope"] or ""):lower()
                local is_global = data.global == true
                    or tostring(response_headers["x-ratelimit-global"]):lower() == "true"
                    or scope == "global"
                local is_shared = scope == "shared"
                local wait_at_top = false
                if is_global and rl and rl.set_global_remaining then
                    rl:set_global_remaining(0, nil, retry_after)
                    wait_at_top = has_acquire or rl.get_global_retry_after ~= nil or rl.is_global_rate_limited ~= nil
                elseif not is_global and not is_shared and retry_after > 0 and rl and rl.set_bucket_backoff then
                    rl:set_bucket_backoff(rate_key, retry_after)
                    wait_at_top = has_acquire or rl.is_rate_limited ~= nil
                end
                rate_limit_attempts = rate_limit_attempts + 1
                if rate_limit_attempts <= MAX_RETRIES then
                    -- Avoid sleeping again at the top of the loop when backoff is enforced there.
                    if not wait_at_top then
                        sleep_fn(retry_after)
                    end
                else
                    error(errors.RateLimited.new("Rate limited by Discord", retry_after), 0)
                end
            elseif res.code >= 500 then
                retry_attempts = retry_attempts + 1
                if retry_attempts <= MAX_RETRIES then
                    sleep_fn(2 ^ (retry_attempts - 1))
                else
                    local _, data = pcall(json.decode, response_body or "")
                    return self:throw_error(res.code, type(data) == "table" and data or response_body)
                end
            elseif res.code >= 400 then
                local _, data = pcall(json.decode, response_body or "")
                return self:throw_error(res.code, type(data) == "table" and data or response_body)
            else
                if res.code == 204 or response_body == nil or response_body == "" then
                    return ""
                end
                local success, result = pcall(json.decode, response_body)
                return success and result or response_body
            end
        end
    end
end

-- GET wrapper
function Client:get(endpoint, options)
    return self:request("GET", endpoint, options)
end

local function copy_options(options)
    local copy = {}
    for k, v in pairs(options) do copy[k] = v end
    return copy
end

function Client:post(endpoint, body, options)
    local req_opts = options and copy_options(options) or {}
    req_opts.body = body
    return self:request("POST", endpoint, req_opts)
end

-- Sends an initial interaction response. Discord authenticates this endpoint
-- with the interaction token embedded in its URL, so auth = false omits the
-- bot Authorization header while retaining User-Agent, encoding, and retries.
function Client:post_interaction_callback(interaction_id, interaction_token, payload, files, options)
    local endpoint = "/interactions/" .. interaction_id .. "/" .. interaction_token .. "/callback"
    if options and options.with_response then
        endpoint = endpoint .. "?with_response=true"
    end
    local req_opts = {
        auth = false,
        body = payload or {},
    }
    if files and #files > 0 then
        req_opts.files = files
    end
    return self:request("POST", endpoint, req_opts)
end

-- PUT wrapper
function Client:put(endpoint, body, options)
    local req_opts = options and copy_options(options) or {}
    req_opts.body = body
    return self:request("PUT", endpoint, req_opts)
end

function Client:patch(endpoint, body, options)
    local req_opts = options and copy_options(options) or {}
    req_opts.body = body
    return self:request("PATCH", endpoint, req_opts)
end

function Client:post_multipart(endpoint, payload, files, options)
    local req_opts = options and copy_options(options) or {}
    req_opts.body = payload
    req_opts.files = files
    return self:request("POST", endpoint, req_opts)
end

function Client:patch_multipart(endpoint, payload, files, options)
    local req_opts = options and copy_options(options) or {}
    req_opts.body = payload
    req_opts.files = files
    return self:request("PATCH", endpoint, req_opts)
end

function Client:put_multipart(endpoint, payload, files, options)
    local req_opts = options and copy_options(options) or {}
    req_opts.body = payload
    req_opts.files = files
    return self:request("PUT", endpoint, req_opts)
end

-- DELETE wrapper
function Client:delete(endpoint, options)
    return self:request("DELETE", endpoint, options)
end

-- Sleep helper delegating to self._sleep or the coroutine timer sleep.
function Client:sleep(seconds)
    local sleep_fn = self._sleep or sleep
    return sleep_fn(seconds)
end

-- Check rate limit and wait if necessary
function Client:check_rate_limit(endpoint)
    if self.ratelimiter and self.ratelimiter:is_rate_limited(endpoint) then
        local retry_after = self.ratelimiter:get_retry_after(endpoint)
        local sleep_fn = self._sleep or sleep
        sleep_fn(retry_after)
        return true
    end
    return false
end

-- Update rate limit from response headers
function Client:update_rate_limit(endpoint, headers)
    if self.ratelimiter then
        self.ratelimiter:update_bucket(endpoint, headers)
    end
end

-- Update global rate limit
function Client:update_global_rate_limit(headers)
    if self.ratelimiter then
        self.ratelimiter:update_global(headers)
    end
end

return Client
