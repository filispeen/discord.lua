-- benchmarks/lua/bench_startup.lua
-- Cold-start and baseline RSS benchmark for discord.lua on Luvit.

local common = require("./common")

local t0 = common.now_ns()
local discord = common.load_discord()
local t_import = common.now_ns()

local bot = discord.Bot({
    intents = { "GUILDS", "GUILD_MESSAGES", "MESSAGE_CONTENT" },
    prefix = "!",
    auto_sync_commands = false,
})

for i = 0, 9 do
    bot:command("cmd_" .. tostring(i), function()
        return nil
    end, "Benchmark command")
end

for _, ev in ipairs({ "ready", "message_create", "guild_create", "guild_delete", "interaction_create" }) do
    bot:on(ev, function()
        return nil
    end)
end

local t_init = common.now_ns()
collectgarbage("collect")
local mem = common.read_memory_mb()

common.emit_result({
    target = "lua",
    suite = "startup",
    library_version = common.library_version(),
    runtime_version = common.runtime_version(),
    import_ms = common.round(common.ns_to_ms(t_import - t0), 3),
    init_ms = common.round(common.ns_to_ms(t_init - t_import), 3),
    in_process_total_ms = common.round(common.ns_to_ms(t_init - t0), 3),
    baseline_rss_mb = mem.rss_mb,
    peak_rss_mb = mem.peak_rss_mb,
    lua_heap_mb = mem.lua_heap_mb,
})

os.exit(0)
