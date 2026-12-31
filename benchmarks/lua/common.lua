-- benchmarks/lua/common.lua
-- Shared timing, memory, JSON, and HTTP helpers for discord.lua benchmarks.

local uv = require("../../lib/core/luv_compat")
local json = require("../../lib/core/json_compat")

local M = {}

M.uv = uv
M.json = json
M.BENCH_MARKER = "BENCH_RESULT:"

function M.load_discord()
    local ok, mod = pcall(require, "../../init")
    if ok then
        return mod
    end
    return require("discord.lua")
end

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

function M.runtime_version()
    local jit_ok, jit_mod = pcall(require, "jit")
    local lua_ver = (jit_ok and jit_mod and jit_mod.version) or _VERSION or "Lua"
    return "Luvit (" .. tostring(lua_ver) .. ")"
end

function M.library_version()
    local ok, pkg = pcall(require, "../../package")
    if ok and type(pkg) == "table" and pkg.version and pkg.version ~= "REPLACE_ME" then
        return tostring(pkg.version)
    end
    return "git-checkout"
end

function M.strip_api_origin(http_base)
    local scheme, host = http_base:match("^(https?://)([^/]+)")
    if scheme and host then
        return scheme .. host
    end
    return http_base
end

local function require_coro_http()
    if package.loaded["coro-channel"] then
        return require("coro-http")
    end
    package.loaded["coro-channel"] = require("../../lib/utils")
    local ok, dep = pcall(require, "coro-http")
    package.loaded["coro-channel"] = nil
    if not ok then
        error(dep, 0)
    end
    return dep
end

function M.http_post_json(url, body_tbl)
    local coro_http = require_coro_http()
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
