-- benchmarks/discordia/bench_gateway.lua
-- Local mock Gateway hydration, caching, and MESSAGE_CREATE burst benchmark for Discordia.

local common = require("./common")

local http_base = os.getenv("BENCH_HTTP_BASE") or ""
http_base = http_base:gsub("/+$", "")
if http_base == "" then
    error("BENCH_HTTP_BASE environment variable is required", 0)
end

-- Redirect Discordia's hardcoded https://discord.com/api/v<N> calls to mock_server.py
common.install_http_redirect(http_base)

local discordia = require("discordia")

local http_origin = common.strip_api_origin(http_base)
local expected_guilds = common.get_env_int("BENCH_GUILDS", 5)
local expected_messages = common.get_env_int("BENCH_MESSAGES", 5000)
local cache_mode = (os.getenv("BENCH_CACHE_MODE") or "aligned"):lower()
local gw_cache_file = common.temp_gateway_file()
os.remove(gw_cache_file)

-- GUILDS (1) | GUILD_MEMBERS (2) | GUILD_MESSAGES (512) | MESSAGE_CONTENT (32768)
local INTENTS = 1 + 2 + 512 + 32768

local client = discordia.Client({
    logLevel = 0,
    logFile = "", -- empty string suppresses discordia.log
    gatewayFile = gw_cache_file,
    gatewayIntents = INTENTS,
    cacheAllMembers = false, -- matches discord.py chunk_guilds_at_startup=False
    autoReconnect = false,
})

local guild_count = 0
local msg_count = 0
local guild_samples = {}
local ready_done = false
local burst_done = false
local t_start = 0
local t_guild_done = 0
local t_burst_start = 0
local t_burst_end = 0
local lookup_ops_per_sec = 0
local cache_rss_mb = 0

local function cleanup_files()
    os.remove(gw_cache_file)
end

local function finish_benchmark()
    local post_mem = common.read_memory_mb()
    local guild_ingest_ms = t_guild_done > 0 and common.ns_to_ms(t_guild_done - t_start) or 0
    local message_burst_ms = t_burst_end > t_burst_start and common.ns_to_ms(t_burst_end - t_burst_start) or 0
    local throughput = 0
    if expected_messages > 0 and message_burst_ms > 0 then
        throughput = expected_messages / math.max(message_burst_ms / 1000.0, 1e-9)
    end

    local channels_cached = 0
    local members_cached = 0
    for _, sample in ipairs(guild_samples) do
        channels_cached = channels_cached + sample.channel_count
        members_cached = members_cached + sample.member_count
    end

    common.emit_result({
        target = "discordia",
        suite = "gateway",
        library_version = common.library_version(),
        runtime_version = common.runtime_version(),
        cache_mode = cache_mode,
        message_cache_limit = common.json.null,
        transport = "json",
        guilds_expected = expected_guilds,
        guilds_cached = guild_count,
        channels_cached = channels_cached,
        members_cached = members_cached,
        messages_expected = expected_messages,
        messages_received = msg_count,
        guild_ingest_ms = common.round(guild_ingest_ms, 3),
        cache_lookup_ops_per_sec = lookup_ops_per_sec,
        cache_rss_mb = cache_rss_mb,
        message_burst_ms = common.round(message_burst_ms, 3),
        message_throughput_eps = common.round(throughput, 1),
        post_burst_rss_mb = post_mem.rss_mb,
        peak_rss_mb = post_mem.peak_rss_mb,
        lua_heap_mb = post_mem.lua_heap_mb,
        note = "Discordia uses WeakCache for messages (no fixed numeric cap)",
    })

    cleanup_files()
    pcall(function()
        client:stop()
    end)
    os.exit(0)
end

client:on("ready", function()
    if ready_done then
        return
    end
    ready_done = true
    t_guild_done = common.now_ns()

    for guild in client.guilds:iter() do
        guild_count = guild_count + 1
        local first_ch = nil
        local ch_count = 0
        for ch in guild.textChannels:iter() do
            if not first_ch then
                first_ch = ch.id
            end
            ch_count = ch_count + 1
        end
        local first_mem = nil
        local mem_count = 0
        for mem in guild.members:iter() do
            if not first_mem then
                first_mem = mem.id
            end
            mem_count = mem_count + 1
        end
        guild_samples[#guild_samples + 1] = {
            guild = guild,
            guild_id = guild.id,
            channel_id = first_ch,
            member_id = first_mem,
            channel_count = ch_count,
            member_count = mem_count,
        }
    end

    local lookups = 10000
    local sample_count = #guild_samples
    if sample_count > 0 then
        local hits = 0
        local t_lk0 = common.now_ns()
        for i = 0, lookups - 1 do
            local sample = guild_samples[(i % sample_count) + 1]
            if client:getGuild(sample.guild_id) ~= nil then
                hits = hits + 1
            end
            if sample.channel_id and client:getChannel(sample.channel_id) ~= nil then
                hits = hits + 1
            end
            if sample.member_id and sample.guild:getMember(sample.member_id) ~= nil then
                hits = hits + 1
            end
        end
        local t_lk1 = common.now_ns()
        if hits < 0 then
            error("unreachable", 0)
        end
        local sec = math.max((t_lk1 - t_lk0) / 1e9, 1e-9)
        lookup_ops_per_sec = common.round((lookups * 3) / sec, 1)
    end

    collectgarbage("collect")
    cache_rss_mb = common.read_memory_mb().rss_mb

    if expected_messages > 0 then
        t_burst_start = common.now_ns()
        coroutine.wrap(function()
            local ok, err = pcall(common.http_post_json, http_origin .. "/bench/start-messages", {})
            if not ok then
                cleanup_files()
                io.stderr:write("bench_gateway start-messages error: " .. tostring(err) .. "\n")
                os.exit(1)
            end
        end)()
    else
        t_burst_start = common.now_ns()
        t_burst_end = t_burst_start
        burst_done = true
        finish_benchmark()
    end
end)

client:on("messageCreate", function()
    if not ready_done or burst_done then
        return
    end
    msg_count = msg_count + 1
    if msg_count >= expected_messages then
        burst_done = true
        t_burst_end = common.now_ns()
        finish_benchmark()
    end
end)

local watchdog = common.uv.new_timer()
watchdog:start(60000, 0, function()
    watchdog:close()
    cleanup_files()
    io.stderr:write("Discordia gateway benchmark timed out (guilds=" .. tostring(guild_count) .. ", messages=" .. tostring(msg_count) .. ")\n")
    pcall(function()
        client:stop()
    end)
    os.exit(1)
end)

t_start = common.now_ns()
client:run("Bot BENCH_FAKE_TOKEN")
