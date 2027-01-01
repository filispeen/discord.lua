require("spec_helper")

local Client = require("./http/client")

describe("HTTP Client interaction callbacks", function()
    it("encodes path and query values and sorts query keys", function()
        local previous_http = package.loaded["coro-http"]
        local received_url
        package.loaded["coro-http"] = {
            request = function(_, url)
                received_url = url
                return { code = 200 }, "{}"
            end,
        }
        local client = Client.new("token")
        client:get("/invites/a b?z=hello world&a=é")
        package.loaded["coro-http"] = previous_http
        assert.equals("https://discord.com/api/v10/invites/a%20b?a=%C3%A9&z=hello%20world", received_url)
    end)

    it("passes coro-http response header pairs to the rate limiter", function()
        local previous_http = package.loaded["coro-http"]
        local received_headers
        package.loaded["coro-http"] = {
            request = function()
                return {
                    code = 200,
                    { "X-RateLimit-Remaining", "4" },
                    { "X-RateLimit-Reset-After", "1.5" },
                    { "Retry-After", "1" },
                }, "{}"
            end,
        }
        local limiter = {
            is_rate_limited = function() return false end,
            update_bucket = function(_, _, headers) received_headers = headers end,
            update_global = function() end,
        }
        Client.new("token", limiter):get("/channels/1/messages")
        package.loaded["coro-http"] = previous_http
        assert.equals("4", received_headers["x-ratelimit-remaining"])
        assert.equals("1.5", received_headers["x-ratelimit-reset-after"])
        assert.equals("1", received_headers["retry-after"])
    end)

    it("keeps major route ids while grouping nested resource ids", function()
        local previous_http = package.loaded["coro-http"]
        package.loaded["coro-http"] = { request = function() return { code = 200 }, "{}" end }
        local keys = {}
        local limiter = {
            is_rate_limited = function() return false end,
            update_bucket = function(_, key) keys[#keys + 1] = key end,
            update_global = function() end,
        }
        local client = Client.new("token", limiter)
        client:get("/channels/10/messages/20")
        client:get("/channels/11/messages/20")
        client:get("/channels/10/messages/21")
        package.loaded["coro-http"] = previous_http
        assert.not_equals(keys[1], keys[2])
        assert.equals(keys[1], keys[3])
    end)
    it("sends an unauthenticated JSON callback request with its configured user agent", function()
        local previous_http = package.loaded["coro-http"]
        local received = nil
        package.loaded["coro-http"] = {
            request = function(method, url, headers, body)
                received = { method = method, url = url, headers = headers, body = body }
                return { code = 204 }, ""
            end,
        }

        local client = Client.new("bot-token")
        client.headers["User-Agent"] = "custom-discord-lua-agent"
        assert.equals("", client:post_interaction_callback("interaction-id", "interaction-token", { type = 8 }))

        package.loaded["coro-http"] = previous_http

        local header_map = {}
        for _, header in ipairs(received.headers) do
            header_map[header[1]] = header[2]
        end
        assert.equals("POST", received.method)
        assert.equals(
            "https://discord.com/api/v10/interactions/interaction-id/interaction-token/callback",
            received.url
        )
        assert.equals("application/json", header_map["Content-Type"])
        assert.equals("custom-discord-lua-agent", header_map["User-Agent"])
        assert.is_nil(header_map["Authorization"])
    end)

    it("keeps bot authorization on ordinary REST requests", function()
        local previous_http = package.loaded["coro-http"]
        local received = nil
        package.loaded["coro-http"] = {
            request = function(method, url, headers, body)
                received = { method = method, url = url, headers = headers, body = body }
                return { code = 200 }, "{}"
            end,
        }

        local client = Client.new("bot-token")
        client:post("/applications/app-id/commands", { name = "play" })

        package.loaded["coro-http"] = previous_http

        local header_map = {}
        for _, header in ipairs(received.headers) do
            header_map[header[1]] = header[2]
        end
        assert.equals("POST", received.method)
        assert.equals("https://discord.com/api/v10/applications/app-id/commands", received.url)
        assert.equals("Bot bot-token", header_map["Authorization"])
        assert.equals("DiscordBot (https://github.com/filispeen/discord.lua, 1.0)", header_map["User-Agent"])
        assert.equals("application/json", header_map["Content-Type"])
    end)

    it("omits Content-Type on bodyless GET requests and URL-encodes X-Audit-Log-Reason", function()
        local previous_http = package.loaded["coro-http"]
        local received = nil
        package.loaded["coro-http"] = {
            request = function(method, url, headers, body)
                received = { method = method, url = url, headers = headers, body = body }
                return { code = 200 }, "{}"
            end,
        }

        local client = Client.new("bot-token")
        client:delete("/channels/1/messages/2", { reason = "100% спам / test" })

        package.loaded["coro-http"] = previous_http

        local header_map = {}
        for _, header in ipairs(received.headers) do
            header_map[header[1]] = header[2]
        end
        assert.is_nil(header_map["Content-Type"])
        assert.equals("100%25%20%D1%81%D0%BF%D0%B0%D0%BC%20%2F%20test", header_map["X-Audit-Log-Reason"])
    end)

    it("treats webhook_token as a major parameter in rate-limit bucket keys", function()
        local previous_http = package.loaded["coro-http"]
        package.loaded["coro-http"] = { request = function() return { code = 200 }, "{}" end }
        local keys = {}
        local limiter = {
            is_rate_limited = function() return false end,
            update_bucket = function(_, key) keys[#keys + 1] = key end,
            update_global = function() end,
        }
        local client = Client.new("token", limiter)
        client:post("/webhooks/100/tokenA", { content = "a" })
        client:post("/webhooks/100/tokenB", { content = "b" })
        client:patch("/webhooks/100/tokenA/messages/1", { content = "c" })
        client:patch("/webhooks/100/tokenA/messages/2", { content = "d" })
        package.loaded["coro-http"] = previous_http
        assert.not_equals(keys[1], keys[2])
        assert.equals(keys[3], keys[4])
    end)

    it("retries 5xx responses with exponential backoff and does not retry 4xx", function()
        local previous_http = package.loaded["coro-http"]
        local calls = 0
        local sleeps = {}
        package.loaded["coro-http"] = {
            request = function()
                calls = calls + 1
                if calls < 3 then
                    return { code = 502 }, "Bad Gateway"
                end
                return { code = 200 }, '{"ok":true}'
            end,
        }
        local client = Client.new("token")
        client._sleep = function(sec) sleeps[#sleeps + 1] = sec end
        local res = client:get("/users/@me")
        assert.equals(3, calls)
        assert.same({ 1, 2 }, sleeps)
        assert.is_true(res.ok)

        calls = 0
        package.loaded["coro-http"] = {
            request = function()
                calls = calls + 1
                return { code = 400 }, '{"message":"Invalid Form Body"}'
            end,
        }
        assert.has_error(function()
            client:get("/users/@me")
        end)
        assert.equals(1, calls)
        package.loaded["coro-http"] = previous_http
    end)

    it("supports with_response query parameter on interaction callbacks", function()
        local previous_http = package.loaded["coro-http"]
        local received_url
        package.loaded["coro-http"] = {
            request = function(_, url)
                received_url = url
                return { code = 200 }, '{"interaction":{"id":"i1"}}'
            end,
        }
        local client = Client.new("token")
        local res = client:post_interaction_callback("i1", "tok", { type = 4, data = { content = "hi" } }, nil, { with_response = true })
        package.loaded["coro-http"] = previous_http
        assert.equals("https://discord.com/api/v10/interactions/i1/tok/callback?with_response=true", received_url)
        assert.equals("i1", res.interaction.id)
    end)

    it("fast-paths clean ASCII endpoints and channel message bucket keys", function()
        local previous_http = package.loaded["coro-http"]
        local urls = {}
        local keys = {}
        package.loaded["coro-http"] = {
            request = function(_, url)
                urls[#urls + 1] = url
                return { code = 200 }, "{}"
            end,
        }
        local limiter = {
            acquire = function() return true, 0 end,
            update_bucket = function(_, key) keys[#keys + 1] = key end,
            update_global = function() end,
        }
        local client = Client.new("token", limiter)
        client:post("/channels/12345/messages", { content = "hi" })
        client:patch("/channels/12345/messages/67890", { content = "edit" })
        client:patch("/channels/12345/messages/99999", { content = "edit2" })
        package.loaded["coro-http"] = previous_http

        assert.equals("https://discord.com/api/v10/channels/12345/messages", urls[1])
        assert.equals("POST:/channels/12345/messages", keys[1])
        assert.equals("PATCH:/channels/12345/messages/:id", keys[2])
        assert.equals("PATCH:/channels/12345/messages/:id", keys[3])
    end)

    it("does not double-sleep on 429 when rate limiter supports backoff", function()
        local previous_http = package.loaded["coro-http"]
        local RateLimiter = require("./http/ratelimiter")
        local calls = 0
        local sleeps = {}
        package.loaded["coro-http"] = {
            request = function()
                calls = calls + 1
                if calls == 1 then
                    return {
                        code = 429,
                        { "Retry-After", "0.05" },
                        { "X-RateLimit-Remaining", "0" },
                        { "X-RateLimit-Reset-After", "0.05" },
                        { "X-RateLimit-Scope", "user" },
                    }, '{"retry_after":0.05,"global":false}'
                end
                return { code = 200 }, '{"id":"1"}'
            end,
        }
        local client = Client.new("token", RateLimiter.Manager.new())
        client._sleep = function(sec)
            sleeps[#sleeps + 1] = sec
            local bucket = client.ratelimiter:get_bucket("POST:/channels/429/messages")
            bucket.reset_at = 0
        end
        local res = client:post("/channels/429/messages", { content = "retry" })
        package.loaded["coro-http"] = previous_http

        assert.equals("1", res.id)
        assert.equals(2, calls)
        assert.equals(1, #sleeps)
    end)

    it("sleeps on 429 when partial limiter lacks acquire/is_rate_limited", function()
        local previous_http = package.loaded["coro-http"]
        local calls = 0
        local sleeps = {}
        package.loaded["coro-http"] = {
            request = function()
                calls = calls + 1
                if calls == 1 then
                    return {
                        code = 429,
                        { "Retry-After", "0.05" },
                        { "X-RateLimit-Scope", "user" },
                    }, '{"retry_after":0.05,"global":false}'
                end
                return { code = 200 }, '{"id":"2"}'
            end,
        }
        local partial_limiter = {
            set_bucket_backoff = function() end,
        }
        local client = Client.new("token", partial_limiter)
        client._sleep = function(sec) sleeps[#sleeps + 1] = sec end
        local res = client:post("/channels/429/messages", { content = "retry" })
        package.loaded["coro-http"] = previous_http

        assert.equals("2", res.id)
        assert.equals(2, calls)
        assert.same({ 0.05 }, sleeps)
    end)

    it("does not throw when package.loaded['coro-http'] is false", function()
        local previous_http = package.loaded["coro-http"]
        package.loaded["coro-http"] = false
        local client = Client.new("token", {
            acquire = function() return true, 0 end,
        })
        -- We only need to verify resolve_http() does not crash with index boolean;
        -- connect will fail cleanly against an invalid port.
        client.base_url = "http://127.0.0.1:1"
        client._sleep = function() end
        local ok, err = pcall(function()
            client:get("/users/@me")
        end)
        package.loaded["coro-http"] = previous_http
        assert.is_false(ok)
        assert.is_nil(tostring(err):find("boolean", 1, true))
    end)
end)
