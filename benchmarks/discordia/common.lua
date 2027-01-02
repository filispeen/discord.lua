-- benchmarks/discordia/common.lua
-- Shared timing, memory, JSON, HTTP redirect, and fixture helpers for Discordia benchmarks.

local uv = require("uv")
local json = require("json")
local coro_http = require("coro-http")

local M = {}

M.uv = uv
M.json = json
M.BENCH_MARKER = "BENCH_RESULT:"

function M.now_ns()
    if uv and uv.hrtime then
        return uv.hrtime()
    end
    return math.floor(os.clock() * 1e9)
end

function M.ns_to_ms(ns)
    return ns / 1000000.0
end

function M.round(value, decimals)
    local mult = 10 ^ (decimals or 3)
    return math.floor(value * mult + 0.5) / mult
end

function M.read_memory_mb()
    local rss_kb = 0
    local hwm_kb = 0
    local f = io.open("/proc/self/status", "r")
    if f then
        for line in f:lines() do
            local rss = line:match("^VmRSS:%s+(%d+)")
            if rss then
                rss_kb = tonumber(rss) or rss_kb
            else
                local hwm = line:match("^VmHWM:%s+(%d+)")
                if hwm then
                    hwm_kb = tonumber(hwm) or hwm_kb
                end
            end
        end
        f:close()
    end
    local lua_heap_mb = collectgarbage("count") / 1024.0
    if rss_kb == 0 then
        rss_kb = lua_heap_mb * 1024.0
    end
    if hwm_kb < rss_kb then
        hwm_kb = rss_kb
    end
    return {
        rss_mb = M.round(rss_kb / 1024.0, 3),
        peak_rss_mb = M.round(hwm_kb / 1024.0, 3),
        lua_heap_mb = M.round(lua_heap_mb, 3),
    }
end

function M.emit_result(payload)
    io.stdout:write(M.BENCH_MARKER .. json.encode(payload) .. "\n")
    io.stdout:flush()
end

function M.get_env_int(name, default)
    local raw = os.getenv(name)
    if not raw or raw == "" then
        return default
    end
    return math.floor(tonumber(raw) or default)
end

function M.get_env_float(name, default)
    local raw = os.getenv(name)
    if not raw or raw == "" then
        return default
    end
    return tonumber(raw) or default
end

function M.get_token()
    local token = os.getenv("DISCORD_BOT_TOKEN")
    if token and token ~= "" then
        return token
    end
    token = os.getenv("DISCORD_BOT_TOKEN_RAW")
    if token and token ~= "" then
        return token
    end
    return ""
end

function M.format_bot_token(token)
    if token:sub(1, 4) == "Bot " then
        return token
    end
    return "Bot " .. token
end

function M.runtime_version()
    local jit_ok, jit_mod = pcall(require, "jit")
    local lua_ver = (jit_ok and jit_mod and jit_mod.version) or _VERSION or "Lua"
    return "Luvit (" .. tostring(lua_ver) .. ")"
end

function M.library_version()
    local ok, pkg = pcall(require, "./deps/discordia/package")
    if ok and type(pkg) == "table" and pkg.version then
        return tostring(pkg.version)
    end
    ok, pkg = pcall(require, "discordia/package")
    if ok and type(pkg) == "table" and pkg.version then
        return tostring(pkg.version)
    end
    return "2.13.1"
end

function M.strip_api_origin(http_base)
    local scheme, host = http_base:match("^(https?://)([^/]+)")
    if scheme and host then
        return scheme .. host
    end
    return http_base
end

function M.temp_gateway_file()
    local tmpdir = (os.getenv("TMPDIR") or "/tmp"):gsub("/+$", "")
    local pid = (uv and uv.getpid and uv.getpid()) or 0
    return tmpdir .. "/discordia_bench_gw_" .. tostring(pid) .. ".json"
end

-- Must be called BEFORE require("discordia"), because Discordia's API.lua captures
-- `local request = http.request` and hardcodes `https://discord.com/api/v<N>`.
function M.install_http_redirect(http_base)
    local base = http_base:gsub("/+$", "")
    local orig_request = coro_http.request
    coro_http.request = function(method, url, headers, body, options)
        if type(url) == "string" then
            local rest = url:match("^https://discord%.com/api/v%d+(.*)$")
            if rest ~= nil then
                url = base .. rest
            end
        end
        return orig_request(method, url, headers, body, options)
    end
end

function M.http_post_json(url, body_tbl)
    local payload = json.encode(body_tbl or {})
    local headers = {
        { "Content-Type", "application/json" },
        { "Connection", "close" },
    }
    local res, body = coro_http.request("POST", url, headers, payload)
    if not res or (res.code and res.code >= 400) then
        error("HTTP POST failed: " .. url .. " status=" .. tostring(res and res.code) .. " body=" .. tostring(body), 0)
    end
    return body
end

function M.sample_guild_payload()
    return {
        id = "200000000000000000",
        name = "Benchmark Guild 0",
        icon = json.null,
        owner_id = "500000000000000000",
        permissions = "104324673",
        afk_timeout = 300,
        verification_level = 0,
        default_message_notifications = 0,
        explicit_content_filter = 0,
        mfa_level = 0,
        member_count = 2,
        large = false,
        unavailable = false,
        roles = {
            {
                id = "200000000000000000",
                name = "@everyone",
                color = 0,
                hoist = false,
                position = 0,
                permissions = "104324673",
                managed = false,
                mentionable = false,
                flags = 0,
            },
        },
        emojis = {},
        stickers = {},
        features = {},
        channels = {
            {
                id = "300000000000000000",
                type = 0,
                guild_id = "200000000000000000",
                position = 0,
                permission_overwrites = {},
                name = "bench-ch-0-0",
                topic = "Benchmark channel 0 in guild 0",
                nsfw = false,
                last_message_id = json.null,
                rate_limit_per_user = 0,
                parent_id = json.null,
                flags = 0,
            },
        },
        members = {
            {
                user = {
                    id = "500000000000000001",
                    username = "bench_user",
                    discriminator = "0",
                    avatar = json.null,
                    bot = false,
                },
                nick = json.null,
                roles = {},
                joined_at = "2026-01-01T00:00:00.000000+00:00",
                deaf = false,
                mute = false,
            },
        },
        voice_states = {},
        presences = {},
    }
end

function M.sample_message_payload(content)
    return {
        id = "600000000000000001",
        type = 0,
        content = content or "!ping arg1 arg2",
        channel_id = "300000000000000000",
        guild_id = "200000000000000000",
        author = {
            id = "500000000000000001",
            username = "bench_user",
            discriminator = "0",
            global_name = "Bench User",
            avatar = json.null,
            bot = false,
            flags = 0,
            public_flags = 0,
        },
        member = {
            nick = json.null,
            avatar = json.null,
            roles = {},
            joined_at = "2026-01-01T00:00:00.000000+00:00",
            deaf = false,
            mute = false,
            flags = 0,
            pending = false,
        },
        attachments = {},
        embeds = {},
        mentions = {},
        mention_roles = {},
        pinned = false,
        mention_everyone = false,
        tts = false,
        timestamp = "2026-01-01T00:00:00.000000+00:00",
        edited_timestamp = json.null,
        flags = 0,
        components = {},
    }
end

return M
