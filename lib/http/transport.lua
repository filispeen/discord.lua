-- lib/http/transport.lua
-- HTTP/1.1 keep-alive transport with TCP_NODELAY and single-write framing
-- for small/medium payloads, eliminating the ~40ms Nagle + Delayed ACK stall
-- on reused keep-alive sockets.

local http_codec = require("http-codec")
local wrapper = require("coro-wrapper")
local uv = require("../core/luv_compat")
local utils = require("../utils")

local secure_socket = nil -- Lazy loaded on first https:// request
local MAX_SINGLE_WRITE_BODY = 65536
local MAX_REDIRECTS = 5

local M = {}

local pool = {}
local dns_cache = {}

local function parse_url(url)
    local protocol, host, hostname, port, path = url:match("^(https?:)//(([^/:]+):?([0-9]*))(/?.*)$")
    if not protocol then
        error("Not a valid http url: " .. tostring(url), 0)
    end
    local tls = protocol == "https:"
    local port_num = (port ~= "" and tonumber(port)) or (tls and 443 or 80)
    if path == "" then
        path = "/"
    end
    return {
        tls = tls,
        host = host,
        hostname = hostname,
        port = port_num,
        path = path,
    }
end

M.parse_url = parse_url

local function assert_resume(thread, ...)
    if coroutine.status(thread) ~= "suspended" then
        return
    end
    local ok, err = coroutine.resume(thread, ...)
    if not ok then
        error(debug.traceback(thread, err), 0)
    end
end

local function make_callback(timeout_ms)
    local thread = coroutine.running()
    local timer, done
    local function cancel()
        if done then return end
        done = true
        if timer then
            timer:stop()
            timer:close()
            timer = nil
        end
    end
    if timeout_ms and timeout_ms > 0 then
        timer = uv.new_timer()
        timer:start(timeout_ms, 0, function()
            if done then return end
            done = true
            timer:close()
            timer = nil
            assert_resume(thread, nil, "timeout")
        end)
    end
    return function(err, data)
        if done then return end
        done = true
        if timer then
            timer:stop()
            timer:close()
            timer = nil
        end
        if err then
            assert_resume(thread, nil, err)
        else
            assert_resume(thread, data or true)
        end
    end, cancel
end

local DNS_TTL_SECONDS = 300

local function resolve_addr(hostname, port, timeout_ms, force_refresh)
    local cache_key = hostname .. ":" .. tostring(port)
    local now = os.time()
    if not force_refresh then
        local cached = dns_cache[cache_key]
        if cached and cached.expires_at > now then
            return cached, true
        end
    else
        dns_cache[cache_key] = nil
    end
    local cb, cancel = make_callback(timeout_ms)
    local ok, err = uv.getaddrinfo(hostname, port, {
        socktype = "stream",
        family = "inet",
    }, cb)
    if not ok then
        cancel()
        return nil, err, false
    end
    local res, resolve_err = coroutine.yield()
    if not res or not res[1] then
        return nil, resolve_err or "DNS resolution failed", false
    end
    local entry = { addr = res[1].addr, port = res[1].port, expires_at = now + DNS_TTL_SECONDS }
    dns_cache[cache_key] = entry
    return entry, false
end

local function close_connection(conn)
    if not conn then return end
    if conn.close then
        pcall(conn.close)
    elseif conn.socket and not conn.socket:is_closing() then
        conn.socket:close()
    end
end

local function connect_tcp(addr, timeout_ms)
    local socket = uv.new_tcp()
    local cb, cancel = make_callback(timeout_ms)
    local ok, connect_err = socket:connect(addr.addr, addr.port, cb)
    if ok then
        ok, connect_err = coroutine.yield()
    else
        cancel()
    end
    if not ok then
        if not socket:is_closing() then
            socket:close()
        end
        return nil, connect_err
    end
    return socket, nil
end

local function open_connection(hostname, port, tls, timeout_ms)
    local addr, addr_err, from_cache = resolve_addr(hostname, port, timeout_ms, false)
    if not addr then
        return nil, addr_err
    end

    local socket, connect_err = connect_tcp(addr, timeout_ms)
    if not socket and from_cache then
        -- Retry once with a fresh DNS lookup only when the failed address came from cache.
        local refreshed, refresh_err = resolve_addr(hostname, port, timeout_ms, true)
        if not refreshed then
            return nil, connect_err or refresh_err
        end
        socket, connect_err = connect_tcp(refreshed, timeout_ms)
    end
    if not socket then
        return nil, connect_err
    end

    -- Disable Nagle's algorithm immediately to avoid 40ms Delayed ACK stalls.
    if socket.nodelay then
        pcall(socket.nodelay, socket, true)
    end

    local dsocket = socket
    if tls then
        if not secure_socket then
            secure_socket = require("secure-socket")
        end
        local wrapped, tls_err = secure_socket(socket, {
            server = false,
            servername = hostname,
        })
        if not wrapped then
            if not socket:is_closing() then
                socket:close()
            end
            return nil, tls_err
        end
        dsocket = wrapped
    end

    local raw_read, raw_write, close = utils.wrapStream(dsocket)
    local read, update_decoder = wrapper.decoder(raw_read, http_codec.decoder())
    return {
        pool_key = hostname .. ":" .. tostring(port) .. (tls and ":1" or ":0"),
        socket = dsocket,
        read = read,
        write = raw_write,
        close = close,
        update_decoder = update_decoder,
        reused = false,
    }
end

local function get_connection(hostname, port, tls, timeout_ms)
    local pool_key = hostname .. ":" .. tostring(port) .. (tls and ":1" or ":0")
    local bucket = pool[pool_key]
    if bucket then
        while #bucket > 0 do
            local conn = bucket[#bucket]
            bucket[#bucket] = nil
            if conn.socket and not conn.socket:is_closing() then
                conn.reused = true
                if conn.socket.ref then
                    conn.socket:ref()
                end
                return conn
            end
        end
    end
    return open_connection(hostname, port, tls, timeout_ms)
end

local function save_connection(conn)
    if not conn or not conn.socket or conn.socket:is_closing() then
        return
    end
    local bucket = pool[conn.pool_key]
    if not bucket then
        bucket = {}
        pool[conn.pool_key] = bucket
    end
    bucket[#bucket + 1] = conn
    if conn.socket.unref then
        conn.socket:unref()
    end
end

local function encode_head(method, path, host, headers, body)
    local parts = { method, " ", path, " HTTP/1.1\r\n" }
    local n = 4
    local has_host = false
    local has_content_length = false
    local is_chunked = false

    if headers then
        for i = 1, #headers do
            local pair = headers[i]
            local key = pair[1]
            local value = tostring(pair[2]):gsub("[\r\n]+", " ")
            local lower_key = key:lower()
            if lower_key == "host" then
                has_host = true
            elseif lower_key == "content-length" then
                has_content_length = true
            elseif lower_key == "transfer-encoding" and value:lower():find("chunked", 1, true) then
                is_chunked = true
            end
            n = n + 1; parts[n] = key
            n = n + 1; parts[n] = ": "
            n = n + 1; parts[n] = value
            n = n + 1; parts[n] = "\r\n"
        end
    end

    if not has_host then
        n = n + 1; parts[n] = "Host: "
        n = n + 1; parts[n] = host
        n = n + 1; parts[n] = "\r\n"
    end

    if type(body) == "string" and not is_chunked and not has_content_length then
        n = n + 1; parts[n] = "Content-Length: "
        n = n + 1; parts[n] = tostring(#body)
        n = n + 1; parts[n] = "\r\n"
    end

    n = n + 1; parts[n] = "\r\n"
    return table.concat(parts), is_chunked
end

local IDEMPOTENT_METHODS = {
    GET = true,
    HEAD = true,
    OPTIONS = true,
}

local function read_response(conn, method)
    local res = conn.read()
    if not res then
        return nil, nil
    end

    local response_body = ""
    if method == "HEAD" then
        conn.update_decoder(http_codec.decoder())
    else
        local chunks = nil
        local first = nil
        local count = 0
        while true do
            local item = conn.read()
            if not item then
                res.keepAlive = false
                break
            end
            if #item == 0 then
                break
            end
            count = count + 1
            if count == 1 then
                first = item
            elseif count == 2 then
                chunks = { first, item }
            else
                chunks[count] = item
            end
        end
        if count == 1 then
            response_body = first
        elseif count > 1 then
            response_body = table.concat(chunks)
        end
    end

    return res, response_body
end

local function do_request(method, url, headers, body, options, redirects_left, retry_reused)
    local uri = parse_url(url)
    local conn, conn_err = get_connection(uri.hostname, uri.port, uri.tls, options.timeout)
    if not conn then
        error("HTTP connect failed: " .. tostring(conn_err), 0)
    end

    local head_bytes, is_chunked = encode_head(method, uri.path, uri.host, headers, body)
    local payload = body
    if is_chunked and type(body) == "string" then
        payload = (#body > 0) and (string.format("%x\r\n", #body) .. body .. "\r\n0\r\n\r\n") or "0\r\n\r\n"
    end

    local write_ok, write_err
    if type(payload) == "string" and #payload > 0 then
        if #payload <= MAX_SINGLE_WRITE_BODY then
            -- Combine headers and body into a single write to avoid extra segments.
            write_ok, write_err = conn.write(head_bytes .. payload)
        else
            write_ok, write_err = conn.write(head_bytes)
            if write_ok then
                write_ok, write_err = conn.write(payload)
            end
        end
    else
        write_ok, write_err = conn.write(head_bytes)
    end

    if not write_ok then
        close_connection(conn)
        if conn.reused and retry_reused > 0 then
            return do_request(method, url, headers, body, options, redirects_left, retry_reused - 1)
        end
        error("HTTP write failed: " .. tostring(write_err), 0)
    end

    local ok, res, response_body = pcall(read_response, conn, method)
    if not ok then
        close_connection(conn)
        error(res, 0)
    end
    if not res then
        close_connection(conn)
        if conn.reused and retry_reused > 0 and IDEMPOTENT_METHODS[method:upper()] then
            return do_request(method, url, headers, body, options, redirects_left, retry_reused - 1)
        end
        error("Connection closed", 0)
    end

    if res.keepAlive then
        save_connection(conn)
    else
        close_connection(conn)
    end

    if method == "GET" and (res.code == 302 or res.code == 307) and options.followRedirects and redirects_left > 0 then
        for i = 1, #res do
            local pair = res[i]
            if pair[1]:lower() == "location" then
                return do_request(method, pair[2], headers, nil, options, redirects_left - 1, 1)
            end
        end
    end

    return res, response_body
end

function M.request(method, url, headers, body, custom_options)
    local options
    if type(custom_options) == "number" then
        options = { timeout = custom_options, followRedirects = true }
    elseif custom_options then
        options = {
            timeout = custom_options.timeout,
            followRedirects = custom_options.followRedirects == nil and true or custom_options.followRedirects,
        }
    else
        options = { followRedirects = true }
    end
    return do_request(method, url, headers, body, options, MAX_REDIRECTS, 1)
end

return M
