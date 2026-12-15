-- spec/commands/cog_spec.lua
-- Tests for cog class (legacy Cog.new and declarative Cog.define / discord.cog)

require("spec_helper")

local discord = require("init")
local M = require("./commands/cog")
local Bot = require("./commands/bot")
local option = require("./interactions/option")
local checks = require("./commands/checks")
local enums = require("./core/enums")

local function make_rest_stub()
    local calls = {}
    return {
        calls = calls,
        request = function(_, method, path, opts)
            table.insert(calls, { method = method, path = path, opts = opts })
            return { ok = true }
        end,
        create_interaction_response = function(_, id, token, payload)
            table.insert(calls, { method = "POST", path = "/interactions/" .. id .. "/" .. token .. "/callback", payload = payload })
            return { ok = true }
        end,
    }
end

local function make_uv_timer_mock()
    local timers = {}
    local uv_mock = {
        new_timer = function()
            local t = { started = false, stopped = false, closed = false }
            function t:start(delay, repeat_ms, cb)
                self.started = true
                self.delay = delay
                self.repeat_ms = repeat_ms
                self.cb = cb
            end
            function t:stop()
                self.stopped = true
            end
            function t:is_closing()
                return self.closed
            end
            function t:close()
                self.closed = true
            end
            table.insert(timers, t)
            return t
        end,
    }
    return uv_mock, timers
end

describe("Cog", function()
    it("creates a new cog", function()
        local cog = M.new("test")

        assert.equals("test", cog.name)
        assert.equals(0, #cog.commands)
        assert.equals(0, #cog.listeners)
    end)

    it("discovers command methods", function()
        local cog = M.new("test")

        -- Simulate registering commands
        cog.command_test = function(ctx, args) return "test" end
        cog.command_another = function(ctx, args) return "another" end
        cog.normal_function = function(ctx) return "normal" end  -- Should not be registered

        local commands = {}
        for method, func in pairs(cog) do
            if method:sub(1, 8) == "command_" then
                table.insert(commands, method)
            end
        end

        assert.equals(2, #commands)
        local cmd_names = {}
        for _, cmd in ipairs(commands) do
            cmd_names[cmd] = true
        end
        assert.is_true(cmd_names["command_test"])
        assert.is_true(cmd_names["command_another"])
    end)

    it("discovers listener methods", function()
        local cog = M.new("test")

        cog.on_ready = function() return "ready" end
        cog.on_message = function(msg) return msg end
        cog.on_other = function() return "other" end

        local listeners = {}
        for method, func in pairs(cog) do
            if method:sub(1, 3) == "on_" then
                table.insert(listeners, method)
            end
        end

        -- Check that all listeners were found (order may vary)
        local has_ready = false
        local has_message = false
        local has_other = false
        for _, listener in ipairs(listeners) do
            if listener == "on_ready" then has_ready = true end
            if listener == "on_message" then has_message = true end
            if listener == "on_other" then has_other = true end
        end
        assert.is_true(has_ready)
        assert.is_true(has_message)
        assert.is_true(has_other)
    end)

    it("does not register private methods", function()
        local cog = M.new("test")

        cog._private = function() return "private" end
        cog.command_test = function(ctx, args) return "test" end

        local commands = {}
        for method in pairs(cog) do
            if method:sub(1, 8) == "command_" then
                table.insert(commands, method)
            end
        end

        assert.equals(1, #commands)
    end)

    it("keeps legacy Cog.new + add_cog + remove_cog working", function()
        local bot = Bot.new()
        local legacy = M.new("Legacy")
        local ran_cmd = false
        local ran_event = false

        legacy.command_hello = function(ctx)
            ran_cmd = true
            return "Legacy:" .. tostring(ctx)
        end

        legacy.on_ready = function(payload)
            ran_event = payload
        end

        bot:add_cog(legacy)
        assert.is_not_nil(bot.cogs.Legacy)
        assert.equals("Legacy:ctx1", bot.commands.hello("ctx1"))
        assert.is_true(ran_cmd)

        bot:emit("ready", "ok")
        assert.equals("ok", ran_event)

        assert.is_true(bot:remove_cog("Legacy"))
        assert.is_nil(bot.cogs.Legacy)
        assert.is_nil(bot.commands.hello)
        ran_event = false
        bot:emit("ready", "after")
        assert.is_false(ran_event)
    end)
end)

describe("Declarative Cog (discord.cog)", function()
    local saved_uv

    before_each(function()
        saved_uv = package.loaded["mock_luv"]
    end)

    after_each(function()
        package.loaded["mock_luv"] = saved_uv
    end)

    it("exports discord.cog as Cog.define", function()
        assert.is_function(discord.cog)
        assert.has_error(function() discord.cog("", {}) end)
        assert.has_error(function() discord.cog("bad", "not-a-table") end)
    end)

    it("registers slash, groups/subgroups, autocomplete, context menus, prefix commands, events, components, modals, and tasks", function()
        local uv_mock, timers = make_uv_timer_mock()
        package.loaded["mock_luv"] = uv_mock

        local rest = make_rest_stub()
        local bot = Bot.new({ prefix = "!" })
        bot.client = { rest = rest }
        bot.service_tag = "svc-42"

        local log = {}
        local shared_opt = option.string("query", "Search query", { required = true })

        local music = discord.cog("Music", {
            guild_ids = { "g1" },
            checks = { checks.guild_only() },

            setup = function(self, b)
                table.insert(log, "setup:" .. self.name .. ":" .. b.service_tag)
            end,
            teardown = function(self, b)
                table.insert(log, "teardown:" .. self.name .. ":" .. b.service_tag)
            end,

            slash = {
                play = {
                    description = "Play a track",
                    options = { shared_opt },
                    autocomplete = {
                        query = function(self, ctx)
                            table.insert(log, "ac:" .. self.bot.service_tag .. ":" .. tostring(ctx.value))
                            return { { name = "Song A", value = "song_a" } }
                        end,
                    },
                    run = function(self, ctx)
                        table.insert(log, "play:" .. self.name .. ":" .. self.bot.service_tag .. ":" .. tostring(ctx.args.query))
                        ctx:reply("Playing " .. ctx.args.query)
                    end,
                },
            },

            groups = {
                queue = {
                    description = "Queue management",
                    commands = {
                        list = {
                            description = "Show queue",
                            run = function(self, ctx)
                                table.insert(log, "queue.list:" .. self.name)
                                ctx:reply("Queue empty")
                            end,
                        },
                    },
                    subgroups = {
                        filter = {
                            description = "Audio filters",
                            commands = {
                                bass = {
                                    description = "Toggle bass",
                                    run = function(self, ctx)
                                        table.insert(log, "queue.filter.bass:" .. self.name)
                                        ctx:reply("Bass toggled")
                                    end,
                                },
                            },
                        },
                    },
                },
            },

            commands = {
                np = {
                    description = "Now playing",
                    run = function(self, ctx)
                        table.insert(log, "prefix.np:" .. self.name)
                        return "now-playing"
                    end,
                },
            },

            user_commands = {
                ["Inspect DJ"] = {
                    run = function(self, ctx)
                        table.insert(log, "user_cmd:" .. self.name)
                        ctx:reply("DJ info")
                    end,
                },
            },

            message_commands = {
                ["Queue Link"] = {
                    run = function(self, ctx)
                        table.insert(log, "msg_cmd:" .. self.name)
                        ctx:reply("Queued link")
                    end,
                },
            },

            events = {
                READY = function(self, data)
                    table.insert(log, "event.ready:" .. self.name .. ":" .. tostring(data.tag))
                end,
                GUILD_CREATE = {
                    once = true,
                    run = function(self, data)
                        table.insert(log, "event.once:" .. tostring(data.id))
                    end,
                },
            },

            components = {
                ["music:skip"] = function(self, ctx)
                    table.insert(log, "comp.exact:" .. self.name)
                    ctx:reply("Skipped")
                end,
                ["music:track:*"] = function(self, ctx)
                    table.insert(log, "comp.wild:" .. tostring(ctx.match))
                    ctx:reply("Track " .. tostring(ctx.match))
                end,
            },

            modals = {
                ["music:playlist:*"] = function(self, ctx)
                    table.insert(log, "modal.wild:" .. tostring(ctx.match))
                    ctx:reply("Saved")
                end,
            },

            tasks = {
                heartbeat = {
                    seconds = 30,
                    run = function(self)
                        table.insert(log, "task:" .. self.name)
                    end,
                },
            },
        })

        bot:add_cog(music)
        assert.equals("setup:Music:svc-42", log[1])
        assert.equals(bot, music.bot)
        -- Shared option table was not mutated in place
        assert.is_nil(shared_opt.autocomplete)

        -- Slash command payload has auto-enabled autocomplete and guild_ids
        local play_cmd = bot.command_tree:get("play", "g1", 1)
        assert.is_not_nil(play_cmd)
        assert.is_true(play_cmd.options[1].autocomplete)

        -- Trigger slash command
        bot:dispatch_interaction({
            id = "i1",
            token = "tok1",
            type = 2,
            guild_id = "g1",
            data = {
                name = "play",
                type = 1,
                options = { { name = "query", type = 3, value = "lofi" } },
            },
        })
        assert.equals("play:Music:svc-42:lofi", log[#log])

        -- Trigger autocomplete (table return auto-responds)
        bot:dispatch_interaction({
            id = "i2",
            token = "tok2",
            type = 4,
            guild_id = "g1",
            data = {
                name = "play",
                type = 1,
                options = { { name = "query", type = 3, value = "so", focused = true } },
            },
        })
        assert.equals("ac:svc-42:so", log[#log])

        -- Trigger group subcommand and subgroup subcommand
        bot:dispatch_interaction({
            id = "i3",
            token = "tok3",
            type = 2,
            guild_id = "g1",
            data = {
                name = "queue",
                type = 1,
                options = { { name = "list", type = 1, options = {} } },
            },
        })
        assert.equals("queue.list:Music", log[#log])

        bot:dispatch_interaction({
            id = "i4",
            token = "tok4",
            type = 2,
            guild_id = "g1",
            data = {
                name = "queue",
                type = 1,
                options = {
                    {
                        name = "filter",
                        type = 2,
                        options = { { name = "bass", type = 1, options = {} } },
                    },
                },
            },
        })
        assert.equals("queue.filter.bass:Music", log[#log])

        -- Trigger user & message context menus
        bot:dispatch_interaction({
            id = "i5",
            token = "tok5",
            type = 2,
            guild_id = "g1",
            data = { name = "Inspect DJ", type = 2 },
        })
        assert.equals("user_cmd:Music", log[#log])

        bot:dispatch_interaction({
            id = "i6",
            token = "tok6",
            type = 2,
            guild_id = "g1",
            data = { name = "Queue Link", type = 3 },
        })
        assert.equals("msg_cmd:Music", log[#log])

        -- Trigger prefix command
        assert.equals("now-playing", bot.commands.np({ guild_id = "g1" }))
        assert.equals("prefix.np:Music", log[#log])

        -- Trigger events (normal + once)
        bot:emit("READY", { tag = "v1" })
        assert.equals("event.ready:Music:v1", log[#log])
        bot:emit("GUILD_CREATE", { id = "g1" })
        assert.equals("event.once:g1", log[#log])
        local count_before = #log
        bot:emit("GUILD_CREATE", { id = "g2" })
        assert.equals(count_before, #log)

        -- Trigger components (exact + wildcard) and modal (wildcard)
        bot:dispatch_interaction({
            id = "i7",
            token = "tok7",
            type = 3,
            data = { custom_id = "music:skip" },
        })
        assert.equals("comp.exact:Music", log[#log])

        bot:dispatch_interaction({
            id = "i8",
            token = "tok8",
            type = 3,
            data = { custom_id = "music:track:99" },
        })
        assert.equals("comp.wild:99", log[#log])

        bot:dispatch_interaction({
            id = "i9",
            token = "tok9",
            type = 5,
            data = { custom_id = "music:playlist:chill" },
        })
        assert.equals("modal.wild:chill", log[#log])

        -- Task started on add_cog and stops on remove_cog
        assert.equals(1, #timers)
        assert.is_true(timers[1].started)
        assert.is_false(timers[1].stopped)

        assert.is_true(bot:remove_cog("Music"))
        assert.is_true(timers[1].stopped)
        assert.equals("teardown:Music:svc-42", log[#log])
        assert.is_nil(bot.cogs.Music)
        assert.is_nil(bot.commands.np)
        assert.is_nil(bot.command_tree:get("play", "g1", 1))
        assert.is_nil(bot.command_tree:get("queue", "g1", 1))
    end)

    it("isolates remove_cog so sibling cogs and root bot resources remain intact", function()
        local uv_mock, timers = make_uv_timer_mock()
        package.loaded["mock_luv"] = uv_mock

        local bot = Bot.new()
        bot.client = { rest = make_rest_stub() }

        local hits = {}
        bot:command("root_cmd", function() table.insert(hits, "root_cmd") end)
        bot:slash_command("root_slash", { description = "Root", callback = function(ctx) table.insert(hits, "root_slash") end })
        bot:on("READY", function() table.insert(hits, "root_ready") end)
        bot:interaction("root:btn", function() table.insert(hits, "root_btn") end)

        local cogA = discord.cog("CogA", {
            slash = {
                alpha = { description = "Alpha", run = function() table.insert(hits, "alpha") end },
            },
            commands = {
                a_cmd = function() table.insert(hits, "a_cmd") end,
            },
            events = {
                READY = function() table.insert(hits, "a_ready") end,
            },
            components = {
                ["a:*"] = function() table.insert(hits, "a_btn") end,
            },
            modals = {
                ["a:modal"] = function() table.insert(hits, "a_modal") end,
            },
            tasks = {
                loop_a = { seconds = 10, run = function() end },
            },
        })

        local cogB = discord.cog("CogB", {
            slash = {
                beta = { description = "Beta", run = function() table.insert(hits, "beta") end },
            },
            commands = {
                b_cmd = function() table.insert(hits, "b_cmd") end,
            },
            events = {
                READY = function() table.insert(hits, "b_ready") end,
            },
            components = {
                ["b:*"] = function() table.insert(hits, "b_btn") end,
            },
            modals = {
                ["b:modal"] = function() table.insert(hits, "b_modal") end,
            },
            tasks = {
                loop_b = { seconds = 10, run = function() end },
            },
        })

        bot:add_cog(cogA)
        bot:add_cog(cogB)

        assert.is_true(bot:remove_cog("CogA"))

        -- CogA resources are gone and its timer stopped
        assert.is_nil(bot.cogs.CogA)
        assert.is_nil(bot.commands.a_cmd)
        assert.is_nil(bot.command_tree:get("alpha"))
        assert.is_true(timers[1].stopped)

        -- CogB and root resources are untouched
        assert.is_not_nil(bot.cogs.CogB)
        assert.is_not_nil(bot.commands.b_cmd)
        assert.is_not_nil(bot.commands.root_cmd)
        assert.is_not_nil(bot.command_tree:get("beta"))
        assert.is_not_nil(bot.command_tree:get("root_slash"))
        assert.is_false(timers[2].stopped)

        bot:emit("READY", {})
        bot:dispatch_interaction({
            id = "c1", token = "t1", type = 3,
            data = { custom_id = "a:1" },
        })
        bot:dispatch_interaction({
            id = "c2", token = "t2", type = 3,
            data = { custom_id = "b:1" },
        })
        bot:dispatch_interaction({
            id = "c3", token = "t3", type = 3,
            data = { custom_id = "root:btn" },
        })
        bot:dispatch_interaction({
            id = "m1", token = "t4", type = 5,
            data = { custom_id = "a:modal" },
        })
        bot:dispatch_interaction({
            id = "m2", token = "t5", type = 5,
            data = { custom_id = "b:modal" },
        })

        assert.same({ "root_ready", "b_ready", "b_btn", "root_btn", "b_modal" }, hits)
    end)

    it("rolls back partial registrations if add_cog fails mid-registration", function()
        local bot = Bot.new()
        local broken = discord.cog("Broken", {
            slash = {
                good = { description = "Good", run = function() end },
            },
            components = {
                ["broken:btn"] = "not-a-function",
            },
        })

        assert.has_error(function()
            bot:add_cog(broken)
        end)
        assert.is_nil(bot.cogs.Broken)
        assert.is_nil(bot.command_tree:get("good"))
    end)

    it("formats 52-bit permissions without scientific notation and supports guild_ids = false global opt-out", function()
        local bot = Bot.new()
        local mod_cog = discord.cog("Mod", {
            guild_ids = { "g1" },
            slash = {
                slowmode = {
                    description = "Bypass slowmode",
                    permissions = discord.Permissions.BYPASS_SLOWMODE,
                    run = function() end,
                },
                about = {
                    description = "Global command",
                    guild_ids = false,
                    run = function() end,
                },
            },
        })

        bot:add_cog(mod_cog)
        local slow = bot.command_tree:get("slowmode", "g1", 1)
        assert.is_not_nil(slow)
        assert.equals("4503599627370496", slow.default_member_permissions)

        local about = bot.command_tree:get("about", nil, 1)
        assert.is_not_nil(about)
        assert.is_nil(about.guild_ids)
    end)

    it("preserves root-overwritten handlers and sibling multi-guild commands on remove_cog", function()
        local bot = Bot.new()
        bot.client = { rest = make_rest_stub() }
        local hits = {}

        local cogA = discord.cog("CogA", {
            guild_ids = { "g1" },
            slash = {
                info = { description = "Info G1", run = function() table.insert(hits, "g1") end },
            },
            components = {
                confirm = function() table.insert(hits, "cogA_confirm") end,
            },
        })
        local cogB = discord.cog("CogB", {
            guild_ids = { "g2" },
            slash = {
                info = { description = "Info G2", run = function() table.insert(hits, "g2") end },
            },
        })

        bot:add_cog(cogA)
        bot:add_cog(cogB)
        -- Root bot overwrites "confirm"
        bot:interaction("confirm", function() table.insert(hits, "root_confirm") end)

        assert.is_true(bot:remove_cog("CogB"))
        assert.is_not_nil(bot.command_tree:get("info", "g1", 1))
        assert.is_not_nil(bot.application_commands.info)

        assert.is_true(bot:remove_cog("CogA"))
        -- Root's overwritten "confirm" handler must still exist
        assert.is_function(bot.interactions.confirm)
        bot:dispatch_interaction({
            id = "c1", token = "t1", type = 3,
            data = { custom_id = "confirm" },
        })
        assert.same({ "root_confirm" }, hits)
    end)

    it("supports tasks auto_start = false and removes once listeners after firing", function()
        local uv_mock, timers = make_uv_timer_mock()
        package.loaded["mock_luv"] = uv_mock

        local bot = Bot.new()
        local once_count = 0
        local cog = discord.cog("Hooks", {
            events = {
                PING = {
                    once = true,
                    run = function() once_count = once_count + 1 end,
                },
            },
            tasks = {
                manual = {
                    seconds = 5,
                    auto_start = false,
                    run = function() end,
                },
            },
        })

        bot:add_cog(cog)
        assert.equals(0, #timers)
        assert.equals(1, #bot.listeners.PING)

        bot:emit("PING")
        assert.equals(1, once_count)
        assert.equals(0, #bot.listeners.PING)
    end)

    it("does not double-register legacy Cog.new when register_commands/register_listeners were called manually", function()
        local bot = Bot.new()
        local legacy = M.new("ManualLegacy")
        local hits = 0
        legacy.on_ready = function() hits = hits + 1 end

        legacy:register_commands(bot, bot.prefix)
        legacy:register_listeners(bot)
        bot:add_cog(legacy)

        bot:emit("ready")
        assert.equals(1, hits)
    end)

    it("inherits cog-level contexts and integration_types with false opt-out", function()
        local bot = Bot.new()
        local cog = discord.cog("GuildOnly", {
            contexts = { enums.INTERACTION_CONTEXT.GUILD },
            integration_types = { 0 },
            slash = {
                play = { description = "Play", run = function() end },
                dm_ok = { description = "DM OK", contexts = false, run = function() end },
            },
            groups = {
                cfg = {
                    description = "Config",
                    commands = {
                        show = { description = "Show", run = function() end },
                    },
                },
            },
        })

        bot:add_cog(cog)
        local play = bot.command_tree:get("play", nil, 1)
        assert.same({ enums.INTERACTION_CONTEXT.GUILD }, play.contexts)
        assert.same({ 0 }, play.integration_types)

        local dm_ok = bot.command_tree:get("dm_ok", nil, 1)
        assert.is_nil(dm_ok.contexts)
        assert.same({ 0 }, dm_ok.integration_types)

        local cfg = bot.command_tree:get("cfg", nil, 1)
        assert.same({ enums.INTERACTION_CONTEXT.GUILD }, cfg.contexts)
    end)
end)
