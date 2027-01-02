-- benchmarks/discordia/bench_startup.lua
-- Cold-start and baseline RSS benchmark for Discordia on Luvit.

local common = require("./common")

local t0 = common.now_ns()
local discordia = require("discordia")
local t_import = common.now_ns()

local client = discordia.Client({
    logLevel = 0,
    logFile = "", -- empty string suppresses discordia.log (nil would use default)
    gatewayFile = "",
})

local commands = {}
for i = 0, 9 do
    commands["cmd_" .. tostring(i)] = function()
        return nil
    end
end

for _, ev in ipairs({ "ready", "messageCreate", "guildAvailable", "guildDelete", "raw" }) do
    client:on(ev, function()
        return nil
    end)
end

local t_init = common.now_ns()
local commands_registered = 0
for _ in pairs(commands) do
    commands_registered = commands_registered + 1
end
collectgarbage("collect")
local mem = common.read_memory_mb()

common.emit_result({
    target = "discordia",
    suite = "startup",
    library_version = common.library_version(),
    runtime_version = common.runtime_version(),
    import_ms = common.round(common.ns_to_ms(t_import - t0), 3),
    init_ms = common.round(common.ns_to_ms(t_init - t_import), 3),
    in_process_total_ms = common.round(common.ns_to_ms(t_init - t0), 3),
    baseline_rss_mb = mem.rss_mb,
    peak_rss_mb = mem.peak_rss_mb,
    lua_heap_mb = mem.lua_heap_mb,
    commands_registered = commands_registered,
})

os.exit(0)
