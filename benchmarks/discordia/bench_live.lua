-- benchmarks/discordia/bench_live.lua
-- Live Discord API benchmark for Discordia (requires DISCORD_BOT_TOKEN or DISCORD_BOT_TOKEN_RAW).

local common = require("./common")
local discordia = require("discordia")

local token = common.get_token()
if token == "" then
    common.emit_result({
        target = "discordia",
        suite = "live",
        error = "DISCORD_BOT_TOKEN (or DISCORD_BOT_TOKEN_RAW) is not set",
    })
    os.exit(1)
end

local function median(values)
    local copy = {}
    for i, v in ipairs(values) do
        copy[i] = v
    end
    table.sort(copy)
    local n = #copy
    if n == 0 then
        return 0
    end
    local mid = math.floor(n / 2)
    if n % 2 == 0 then
        return (copy[mid] + copy[mid + 1]) / 2.0
    end
    return copy[mid + 1]
end

local function percentile(values, pct)
    local n = #values
    if n == 0 then
        return 0
    end
    local copy = {}
    for i, v in ipairs(values) do
        copy[i] = v
    end
    table.sort(copy)
    local idx = math.ceil((pct / 100.0) * n)
    if idx < 1 then idx = 1 end
    if idx > n then idx = n end
    return copy[idx]
end

local gw_cache_file = common.temp_gateway_file()
os.remove(gw_cache_file)

local client = discordia.Client({
    logLevel = 0,
    logFile = "", -- empty string suppresses discordia.log
    gatewayFile = gw_cache_file,
    gatewayIntents = 1 + 512, -- GUILDS | GUILD_MESSAGES
    autoReconnect = false,
    routeDelay = 0, -- avoid 250ms default mutex sleep inflating GET /users/@me RTT
})

local t_start = 0
local t_ready = 0
local done = false

client:on("ready", function()
    if done then
        return
    end
    done = true
    t_ready = common.now_ns()

    local settle_timer = common.uv.new_timer()
    settle_timer:start(2000, 0, function()
        settle_timer:close()
        coroutine.wrap(function()
            local ok, err = pcall(function()
                local rest_samples_ms = {}
                for i = 1, 5 do
                    local r0 = common.now_ns()
                    local data, req_err = client._api:getCurrentUser()
                    if not data then
                        error("GET /users/@me failed: " .. tostring(req_err), 0)
                    end
                    rest_samples_ms[i] = common.round(common.ns_to_ms(common.now_ns() - r0), 3)
                end

                local mem = common.read_memory_mb()
                local guilds_cached = 0
                local channels_cached = 0
                for guild in client.guilds:iter() do
                    guilds_cached = guilds_cached + 1
                    for _ in guild.textChannels:iter() do
                        channels_cached = channels_cached + 1
                    end
                end

                common.emit_result({
                    target = "discordia",
                    suite = "live",
                    library_version = common.library_version(),
                    runtime_version = common.runtime_version(),
                    connect_to_ready_ms = common.round(common.ns_to_ms(t_ready - t_start), 3),
                    ready_rss_mb = mem.rss_mb,
                    peak_rss_mb = mem.peak_rss_mb,
                    lua_heap_mb = mem.lua_heap_mb,
                    guilds_cached = guilds_cached,
                    channels_cached = channels_cached,
                    gateway_ping_ms = common.json.null,
                    rest_me_median_ms = common.round(median(rest_samples_ms), 3),
                    rest_me_p95_ms = common.round(percentile(rest_samples_ms, 95), 3),
                    rest_me_samples_ms = rest_samples_ms,
                })

                os.remove(gw_cache_file)
                pcall(function()
                    client:stop()
                end)
                os.exit(0)
            end)
            if not ok then
                os.remove(gw_cache_file)
                io.stderr:write("discordia bench_live error: " .. tostring(err) .. "\n")
                os.exit(1)
            end
        end)()
    end)
end)

local watchdog = common.uv.new_timer()
watchdog:start(30000, 0, function()
    watchdog:close()
    os.remove(gw_cache_file)
    io.stderr:write("Discordia live benchmark timed out\n")
    pcall(function()
        client:stop()
    end)
    os.exit(1)
end)

t_start = common.now_ns()
client:run(common.format_bot_token(token))
