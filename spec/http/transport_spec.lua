-- spec/http/transport_spec.lua
-- Tests for the TCP_NODELAY single-write HTTP/1.1 keep-alive transport.

require("spec_helper")

local uv = require("./core/luv_compat")
local transport = require("./http/transport")

describe("HTTP transport", function()
    it("parses HTTP and HTTPS URLs with default and explicit ports", function()
        local u1 = transport.parse_url("http://127.0.0.1:8080/api/v10/channels/1/messages")
        assert.is_false(u1.tls)
        assert.equals("127.0.0.1:8080", u1.host)
        assert.equals("127.0.0.1", u1.hostname)
        assert.equals(8080, u1.port)
        assert.equals("/api/v10/channels/1/messages", u1.path)

        local u2 = transport.parse_url("https://discord.com")
        assert.is_true(u2.tls)
        assert.equals("discord.com", u2.hostname)
        assert.equals(443, u2.port)
        assert.equals("/", u2.path)

        assert.has_error(function()
            transport.parse_url("ftp://example.com/file")
        end)
    end)

    it("handles keep-alive POST and GET requests against a local TCP server", function()
        if not uv or not uv.new_tcp or not uv.run then
            return
        end

        local server = uv.new_tcp()
        assert(server:bind("127.0.0.1", 0))
        local port = server:getsockname().port
        local req_count = 0
        local client_socks = {}

        local function close_all()
            for i = 1, #client_socks do
                local s = client_socks[i]
                if s and not s:is_closing() then
                    s:close()
                end
            end
            if not server:is_closing() then
                server:close()
            end
        end

        assert(server:listen(16, function(err)
            if err then return end
            local sock = uv.new_tcp()
            client_socks[#client_socks + 1] = sock
            server:accept(sock)
            local buf = ""
            sock:read_start(function(read_err, chunk)
                if read_err or not chunk then
                    if not sock:is_closing() then sock:close() end
                    return
                end
                buf = buf .. chunk
                while true do
                    local head_end = buf:find("\r\n\r\n", 1, true)
                    if not head_end then break end
                    local head = buf:sub(1, head_end - 1)
                    local cl = tonumber(head:match("[Cc]ontent%-[Ll]ength:%s*(%d+)")) or 0
                    if #buf < head_end + 3 + cl then break end
                    local body = buf:sub(head_end + 4, head_end + 3 + cl)
                    buf = buf:sub(head_end + 4 + cl)
                    req_count = req_count + 1
                    local conn_hdr = req_count >= 2 and "close" or "keep-alive"
                    local resp_body = '{"n":' .. tostring(req_count) .. ',"len":' .. tostring(#body) .. '}'
                    local resp = "HTTP/1.1 200 OK\r\n"
                        .. "Content-Type: application/json\r\n"
                        .. "Content-Length: " .. tostring(#resp_body) .. "\r\n"
                        .. "Connection: " .. conn_hdr .. "\r\n\r\n"
                        .. resp_body
                    sock:write(resp)
                end
            end)
        end))

        local done = false
        local timed_out = false
        local r1, b1, r2, b2, req_err

        local watchdog = uv.new_timer()
        watchdog:start(5000, 0, function()
            timed_out = true
            done = true
            close_all()
        end)

        local co = coroutine.create(function()
            local ok, e = pcall(function()
                r1, b1 = transport.request(
                    "POST",
                    "http://127.0.0.1:" .. tostring(port) .. "/api/v10/channels/1/messages",
                    { { "Content-Type", "application/json" } },
                    '{"content":"hello"}'
                )
                r2, b2 = transport.request(
                    "GET",
                    "http://127.0.0.1:" .. tostring(port) .. "/api/v10/users/@me",
                    {}
                )
            end)
            if not ok then req_err = e end
            done = true
            watchdog:stop()
            watchdog:close()
            close_all()
        end)
        assert(coroutine.resume(co))
        while not done do
            uv.run("once")
        end
        if not watchdog:is_closing() then
            watchdog:stop()
            watchdog:close()
        end
        close_all()
        for _ = 1, 4 do
            uv.run("nowait")
        end

        assert.is_false(timed_out)
        assert.is_nil(req_err)
        assert.is_true(done)
        assert.equals(200, r1.code)
        assert.equals('{"n":1,"len":19}', b1)
        assert.equals(200, r2.code)
        assert.equals('{"n":2,"len":0}', b2)
        assert.equals(2, req_count)
    end)
end)
