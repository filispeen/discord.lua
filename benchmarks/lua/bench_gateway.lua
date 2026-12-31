-- benchmarks/lua/bench_gateway.lua
-- Local mock Gateway hydration, caching, and MESSAGE_CREATE burst benchmark for discord.lua.

local common = require("./common")
local discord = common.load_discord()
local MessageStore = require("../../lib/cache/message_store")

local http_base = os.getenv("BENCH_HTTP_BASE") or ""
http_base = http_base:gsub("/+$", "")
if http_base == "" then
    error("BENCH_HTTP_BASE environment variable is required", 0)
end

local http_origin = common.strip_api_origin(http_base)
local expected_guilds = common.get_env_int("BENCH_GUILDS", 5)
local expected_messages = common.get_env_int("BENCH_MESSAGES", 5000)
local cache_mode = (os.getenv("BENCH_CACHE_MODE") or "aligned"):lower()
local message_cache_limit = common.get_env_int("BENCH_MESSAGE_CACHE", 1000)

local bot = discord.Bot({
    intents = { "GUILDS", "GUILD_MEMBERS", "GUILD_MESSAGES", "MESSAGE_CONTENT" },
    prefix = "!",
    auto_sync_commands = false,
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
        target = "lua",
        suite = "gateway",
        library_version = common.library_version(),
        runtime_version = common.runtime_version(),
        cache_mode = cache_mode,
        message_cache_limit = cache_mode == "aligned" and message_cache_limit or 10000,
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
    })

    if bot.client then
        pcall(function()
            bot.client:stop_gateway()
        end)
    end
    os.exit(0)
end

local function on_all_guilds_ingested()
    if ready_done then
        return
    end
    ready_done = true
    t_guild_done = common.now_ns()

    local lookups = 10000
    local sample_count = #guild_samples
    if sample_count > 0 then
        local hits = 0
        local t_lk0 = common.now_ns()
        for i = 0, lookups - 1 do
            local sample = guild_samples[(i % sample_count) + 1]
            if bot.client.guilds[sample.guild_id] ~= nil then
                hits = hits + 1
            end
            if sample.channel_id and bot.client.channels:get(sample.channel_id) ~= nil then
                hits = hits + 1
            end
            if sample.member_id and bot.client.members:get(sample.guild_id, sample.member_id) ~= nil then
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
        common.http_post_json(http_origin .. "/bench/start-messages", {})
    else
        t_burst_start = common.now_ns()
        t_burst_end = t_burst_start
        burst_done = true
        finish_benchmark()
    end
end

bot:on("guild_create", function(data)
    if ready_done then
        return
    end
    guild_count = guild_count + 1
    if data and data.id then
        local first_ch = data.channels and data.channels[1] and data.channels[1].id or nil
        local first_mem = data.members and data.members[1] and data.members[1].user and data.members[1].user.id or nil
        table.insert(guild_samples, {
            guild_id = data.id,
            channel_id = first_ch,
            member_id = first_mem,
            channel_count = data.channels and #data.channels or 0,
            member_count = data.members and #data.members or 0,
        })
    end
    if guild_count >= expected_guilds then
        on_all_guilds_ingested()
    end
end)

bot:on("message_create", function()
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
    io.stderr:write("Gateway benchmark timed out (guilds=" .. tostring(guild_count) .. ", messages=" .. tostring(msg_count) .. ")\n")
    if bot.client then
        pcall(function()
            bot.client:stop_gateway()
        end)
    end
    os.exit(1)
end)

coroutine.wrap(function()
    local ok, err = pcall(function()
        bot.token = "BENCH_FAKE_TOKEN"
        bot:connect()
        bot.http.base_url = http_base
        if cache_mode == "aligned" then
            bot.client.messages = MessageStore.new(message_cache_limit)
        end
        t_start = common.now_ns()
        bot.client:start_gateway()
        if expected_guilds == 0 then
            on_all_guilds_ingested()
        end
    end)
    if not ok then
        io.stderr:write("bench_gateway error: " .. tostring(err) .. "\n")
        os.exit(1)
    end
end)()
