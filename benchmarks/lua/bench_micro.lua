-- benchmarks/lua/bench_micro.lua
-- Microbenchmarks (Embed, UI View, Message parse, command dispatch, mock REST) for discord.lua.

local common = require("./common")
local discord = common.load_discord()
local Message = require("../../lib/models/message")
local HttpClient = require("../../lib/http/client")
local RateLimiter = require("../../lib/http/ratelimiter")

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
    local ui_iters = math.max(50, math.floor(5000 * scale))
    local parse_iters = math.max(50, math.floor(10000 * scale))
    local dispatch_iters = math.max(50, math.floor(5000 * scale))
    local rest_seq_iters = math.max(10, math.floor(200 * scale))
    local rest_conc_iters = math.max(10, math.floor(200 * scale))

    local results = {}

    -- 1. Embed build + JSON serialize
    local t0 = common.now_ns()
    local last_bytes = 0
    for i = 1, embed_iters do
        local embed = discord.Embed.new({
            title = "Benchmark Embed " .. tostring(i),
            description = "Comparing Embed builder and JSON serialization overhead.",
            url = "https://example.com/bench",
            color = 0x5865F2,
        })
        embed:with_author("BenchAuthor", "https://example.com", "https://example.com/icon.png")
        embed:with_footer("Benchmark footer", "https://example.com/footer.png")
        embed:with_thumbnail("https://example.com/thumb.png")
        embed:with_image("https://example.com/image.png")
        for f = 0, 4 do
            embed:with_field("Field " .. tostring(f), "Value " .. tostring(f), (f % 2) == 0)
        end
        last_bytes = #embed:to_json()
    end
    results.embed_build_serialize = metric(embed_iters, common.now_ns() - t0, { last_bytes = last_bytes })

    -- 2. UI View (Buttons + Select) build + JSON serialize
    t0 = common.now_ns()
    for i = 1, ui_iters do
        local view = discord.ui.View.new()
        view:add(discord.ui.Button.new({
            label = "Primary",
            style = "primary",
            custom_id = "btn_p_" .. tostring(i),
        }))
        view:add(discord.ui.Button.new({
            label = "Secondary",
            style = "secondary",
            custom_id = "btn_s_" .. tostring(i),
        }))
        view:add(discord.ui.Button.new({
            label = "Docs",
            style = "link",
            url = "https://example.com/docs",
        }))
        local options = {}
        for o = 0, 4 do
            options[o + 1] = {
                label = "Option " .. tostring(o),
                value = "opt_" .. tostring(o),
                description = "Desc " .. tostring(o),
            }
        end
        view:add(discord.ui.Select.new({
            custom_id = "sel_" .. tostring(i),
            placeholder = "Pick an option",
            min_values = 1,
            max_values = 1,
            options = options,
        }))
        last_bytes = #common.json.encode(view:to_components())
    end
    results.ui_components_serialize = metric(ui_iters, common.now_ns() - t0, { last_bytes = last_bytes })

    -- 3. Raw JSON -> Message model parse
    local raw_msg_json = common.json.encode(common.sample_message_payload("Hello benchmark world!"))
    local parsed_chars = 0
    t0 = common.now_ns()
    for _ = 1, parse_iters do
        local parsed = common.json.decode(raw_msg_json)
        local msg = Message.new(parsed)
        parsed_chars = parsed_chars + #(msg.content or "")
    end
    results.model_parse_message = metric(parse_iters, common.now_ns() - t0, { parsed_chars = parsed_chars })

    -- 4. Prefix command dispatch
    local bot = discord.Bot({ prefix = "!", auto_sync_commands = false })
    local dispatch_hits = 0
    for i = 0, 19 do
        local name = (i == 0) and "ping" or ("cmd_" .. tostring(i))
        bot:command(name, function()
            dispatch_hits = dispatch_hits + 1
        end, "Benchmark command")
    end
    local cmd_msg = Message.new(common.sample_message_payload("!ping arg1 arg2"))
    t0 = common.now_ns()
    for _ = 1, dispatch_iters do
        bot:dispatch_message(cmd_msg)
    end
    results.prefix_command_dispatch = metric(dispatch_iters, common.now_ns() - t0, { invoked = dispatch_hits })

    -- 5. Mock REST throughput + 429 retry recovery
    local http_base = os.getenv("BENCH_HTTP_BASE") or ""
    http_base = http_base:gsub("/+$", "")
    if http_base ~= "" then
        local http_client = HttpClient.new("BENCH_FAKE_TOKEN", RateLimiter.Manager.new())
        http_client.base_url = http_base

        local channel_ids = {}
        for i = 0, 9 do
            channel_ids[i + 1] = string.format("3000000000000000%02d", i)
        end

        -- 429 retry-after recovery BEFORE throughput bursts so global 50 req/s bucket is fresh
        t0 = common.now_ns()
        local rl_ok, rl_resp = pcall(function()
            return http_client:post("/channels/429000/messages", { content = "retry-test" })
        end)
        local rl_elapsed_ms = common.ns_to_ms(common.now_ns() - t0)
        results.rest_429_recovery = {
            ok = rl_ok and type(rl_resp) == "table" and rl_resp.id ~= nil,
            elapsed_ms = common.round(rl_elapsed_ms, 3),
        }

        -- Sequential
        t0 = common.now_ns()
        for i = 0, rest_seq_iters - 1 do
            local ch_id = channel_ids[(i % #channel_ids) + 1]
            http_client:post("/channels/" .. ch_id .. "/messages", { content = "bench" })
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
                    local ok, err = pcall(function()
                        http_client:post("/channels/" .. ch_id .. "/messages", { content = "bench" })
                    end)
                    if not ok then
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
        target = "lua",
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
        io.stderr:write("bench_micro error: " .. tostring(err) .. "\n")
        os.exit(1)
    end
end)()
