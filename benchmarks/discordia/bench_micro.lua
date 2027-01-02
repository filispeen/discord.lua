-- benchmarks/discordia/bench_micro.lua
-- Microbenchmarks (Embed table + JSON, Message parse, manual prefix dispatch, mock REST) for Discordia.

local common = require("./common")

local http_base = os.getenv("BENCH_HTTP_BASE") or ""
http_base = http_base:gsub("/+$", "")
if http_base ~= "" then
    common.install_http_redirect(http_base)
end

local discordia = require("discordia")
local json = common.json

local function metric(iterations, elapsed_ns, extra)
    local total_ms = common.ns_to_ms(elapsed_ns)
    local ops_per_sec = iterations / math.max(elapsed_ns / 1e9, 1e-9)
    local avg_us = (elapsed_ns / 1000.0) / math.max(iterations, 1)
    local out = {
        iterations = iterations,
        total_ms = common.round(total_ms, 3),
        ops_per_sec = common.round(ops_per_sec, 1),
        avg_us = common.round(avg_us, 3),
    }
    if extra then
        for k, v in pairs(extra) do
            out[k] = v
        end
    end
    return out
end

local function run_benchmarks()
    local scale = math.max(0.05, common.get_env_float("BENCH_MICRO_SCALE", 1.0))
    local embed_iters = math.max(50, math.floor(10000 * scale))
    local parse_iters = math.max(50, math.floor(10000 * scale))
    local dispatch_iters = math.max(50, math.floor(5000 * scale))
    local rest_seq_iters = math.max(10, math.floor(200 * scale))
    local rest_conc_iters = math.max(10, math.floor(200 * scale))

    local results = {}

    -- 1. Embed build + JSON serialize (Discordia has no Embed builder class; uses plain tables)
    local t0 = common.now_ns()
    local last_bytes = 0
    for i = 1, embed_iters do
        local embed = {
            title = "Benchmark Embed " .. tostring(i),
            description = "Comparing Embed builder and JSON serialization overhead.",
            url = "https://example.com/bench",
            color = 0x5865F2,
            author = {
                name = "BenchAuthor",
                url = "https://example.com",
                icon_url = "https://example.com/icon.png",
            },
            footer = {
                text = "Benchmark footer",
                icon_url = "https://example.com/footer.png",
            },
            thumbnail = { url = "https://example.com/thumb.png" },
            image = { url = "https://example.com/image.png" },
            fields = {},
        }
        local fields = embed.fields
        for f = 0, 4 do
            fields[f + 1] = {
                name = "Field " .. tostring(f),
                value = "Value " .. tostring(f),
                inline = (f % 2) == 0,
            }
        end
        last_bytes = #json.encode(embed)
    end
    results.embed_build_serialize = metric(embed_iters, common.now_ns() - t0, {
        last_bytes = last_bytes,
        note = "raw Lua table + json.encode (Discordia has no Embed builder class)",
    })

    -- 2. UI View/Components intentionally omitted (Discordia v2.13.1 has no Components/UI builder API)

    -- Seed a local Client/Guild/TextChannel for Message construction and REST
    local client = discordia.Client({
        logLevel = 0,
        logFile = "", -- empty string suppresses discordia.log
        gatewayFile = "",
        autoReconnect = false,
        routeDelay = 0, -- measure HTTP throughput rather than Discordia's 250ms default per-route sleep
    })
    local guild_data = common.sample_guild_payload()
    local guild = client._guilds:_insert(guild_data)
    local channel = guild:getChannel("300000000000000000")
    local Message = channel._messages._constructor

    -- 3. Raw JSON -> Message model parse
    local raw_msg_json = json.encode(common.sample_message_payload("Hello benchmark world!"))
    local parsed_chars = 0
    t0 = common.now_ns()
    for _ = 1, parse_iters do
        local parsed = json.decode(raw_msg_json, 1, json.null)
        local msg = Message(parsed, channel)
        parsed_chars = parsed_chars + #(msg.content or "")
    end
    results.model_parse_message = metric(parse_iters, common.now_ns() - t0, { parsed_chars = parsed_chars })

    -- 4. Idiomatic prefix command router (Discordia has no built-in prefix command framework)
    local prefix = "!"
    local commands = {}
    local dispatch_hits = 0
    for i = 0, 19 do
        local name = (i == 0) and "ping" or ("cmd_" .. tostring(i))
        commands[name] = function()
            dispatch_hits = dispatch_hits + 1
        end
    end
    local cmd_msg = Message(common.sample_message_payload("!ping arg1 arg2"), channel)
    t0 = common.now_ns()
    for _ = 1, dispatch_iters do
        local content = cmd_msg.content
        if not cmd_msg.author.bot and content:sub(1, #prefix) == prefix then
            local parts = {}
            local n = 0
            for token in content:sub(#prefix + 1):gmatch("%S+") do
                n = n + 1
                parts[n] = token
            end
            local cmd_name = parts[1]
            local handler = cmd_name and commands[cmd_name]
            if handler then
                handler(cmd_msg, parts)
            end
        end
    end
    results.prefix_command_dispatch = metric(dispatch_iters, common.now_ns() - t0, {
        invoked = dispatch_hits,
        note = "manual table router (splits args; no built-in prefix framework)",
    })

    -- 5. Mock REST throughput + 429 retry recovery
    if http_base ~= "" then
        client._api._token = "Bot BENCH_FAKE_TOKEN"

        local channel_ids = {}
        for i = 0, 9 do
            channel_ids[i + 1] = string.format("3000000000000000%02d", i)
        end

        -- 429 retry-after recovery BEFORE throughput bursts
        t0 = common.now_ns()
        local rl_ok, rl_resp = pcall(function()
            return client._api:createMessage("429000", { content = "retry-test" })
        end)
        local rl_elapsed_ms = common.ns_to_ms(common.now_ns() - t0)
        results.rest_429_recovery = {
            ok = rl_ok and type(rl_resp) == "table" and rl_resp.id ~= nil,
            elapsed_ms = common.round(rl_elapsed_ms, 3),
            note = "Discordia v2.13.1 treats v10 retry_after seconds (0.05) as ms",
        }

        -- Sequential
        t0 = common.now_ns()
        for i = 0, rest_seq_iters - 1 do
            local ch_id = channel_ids[(i % #channel_ids) + 1]
            local res, err = client._api:createMessage(ch_id, { content = "bench" })
            if not res then
                error("Sequential REST request failed: " .. tostring(err), 0)
            end
        end
        results.rest_sequential = metric(rest_seq_iters, common.now_ns() - t0)

        -- Concurrent (concurrency=10 across 10 channels using coroutines)
        local concurrency = 10
        local next_idx = 0
        local done_workers = 0
        local worker_err = nil
        local main_thread = coroutine.running()

        t0 = common.now_ns()
        for _ = 1, concurrency do
            local co = coroutine.create(function()
                while true do
                    local idx = next_idx
                    next_idx = next_idx + 1
                    if idx >= rest_conc_iters then
                        break
                    end
                    local ch_id = channel_ids[(idx % #channel_ids) + 1]
                    local ok, res, err = pcall(function()
                        return client._api:createMessage(ch_id, { content = "bench" })
                    end)
                    if not ok then
                        worker_err = res
                        break
                    elseif not res then
                        worker_err = err
                        break
                    end
                end
                done_workers = done_workers + 1
                if done_workers == concurrency and coroutine.status(main_thread) == "suspended" then
                    coroutine.resume(main_thread)
                end
            end)
            coroutine.resume(co)
        end
        if done_workers < concurrency then
            coroutine.yield()
        end
        if worker_err then
            error("Concurrent REST benchmark failed: " .. tostring(worker_err), 0)
        end
        results.rest_concurrent = metric(rest_conc_iters, common.now_ns() - t0, { concurrency = concurrency })
    end

    local mem = common.read_memory_mb()
    common.emit_result({
        target = "discordia",
        suite = "micro",
        library_version = common.library_version(),
        runtime_version = common.runtime_version(),
        scale = scale,
        metrics = results,
        rss_mb = mem.rss_mb,
        peak_rss_mb = mem.peak_rss_mb,
        lua_heap_mb = mem.lua_heap_mb,
    })

    os.exit(0)
end

coroutine.wrap(function()
    local ok, err = pcall(run_benchmarks)
    if not ok then
        io.stderr:write("discordia bench_micro error: " .. tostring(err) .. "\n")
        os.exit(1)
    end
end)()
