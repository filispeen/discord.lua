-- spec/commands/bot_spec.lua
-- Tests for bot class

-- Setup package path to find lib modules
require("spec_helper")

-- Mock json so Bot:connect() -> Client:_create_http() -> http.client can
-- load without a real luvit environment; nothing in this spec's tests
-- actually sends a request, so encode/decode are never exercised.
package.loaded["json"] = {
    encode = function(value) return "" end,
    decode = function(value) return {} end,
}

-- Clear module cache to ensure fresh load
-- Don't clear core.class - checks_spec loads it first
package.loaded["commands.bot"] = nil

local Bot = require("./commands/bot")

local function table_count(t)
    local n = 0
    for _ in pairs(t) do
        n = n + 1
    end
    return n
end

describe("Bot", function()
    it("rethrows the original error object from run", function()
        local bot = Bot.new()
        local original = { message = "original" }
        bot.connect = function() error(original, 0) end
        local ok, err = pcall(function() bot:run("token") end)
        assert.is_false(ok)
        assert.equals(original, err)
    end)
    it("isolates errors raised by event listeners", function()
        local bot = Bot.new()
        local received
        local later_called = false
        bot:on("event_error", function(event, err)
            received = { event = event, err = err }
        end)
        bot:on("sample", function() error("listener failed") end)
        bot:on("sample", function() later_called = true end)
        bot:emit("sample")
        assert.equals("sample", received.event)
        assert.is_truthy(tostring(received.err):find("listener failed", 1, true))
        assert.is_true(later_called)
    end)
    it("dispatches interaction_create through the public client event API", function()
        local bot = Bot.new()
        local received = nil
        bot.dispatch_interaction = function(_self, interaction)
            received = interaction
        end

        bot.token = "token"
        bot:connect()
        bot.client:emit("interaction_create", { id = "interaction1" })

        assert.equals("interaction1", received.id)
    end)

    it("creates a new bot", function()
        local bot = Bot.new(513, {})

        assert.is_nil(bot.token)
        assert.equals(513, bot.intents)
        assert.same({}, bot.ratelimiter)
        assert.equals(0, table_count(bot.commands))
        assert.equals(0, table_count(bot.cogs))
        assert.equals("!", bot.prefix)
    end)

    it("accepts the token only at run", function()
        assert.has_error(function() Bot.new("token") end)
        assert.has_error(function() Bot.new(nil, 513) end)
        local bot = Bot.new(513)
        assert.has_error(function() bot:run() end)
        assert.is_nil(bot.token)
        bot.connect = function(self)
            assert.equals("token", self.token)
            self.client = { start_gateway = function() end }
        end
        assert.equals(bot, bot:run("token"))
    end)

    it("registers a command", function()
        local bot = Bot.new()
        local handler = function(ctx, args) return "test" end
        bot:register_command("test", handler, "!")

        assert.equals(handler, bot.commands["test"])
        assert.equals("!", bot.prefixes["test"])
    end)

    it("registers an application command", function()
        local bot = Bot.new()
        bot:register_application_command("test", {name = "test", description = "A test command"})

        assert.equals(1, table_count(bot.application_commands))
        assert.equals("test", bot.application_commands["test"].name)
    end)

    it("unregisters a command", function()
        local bot = Bot.new()
        bot:register_command("test", function(ctx, args) return "test" end, "!")
        bot:unregister_command("test")

        assert.equals(nil, bot.commands["test"])
        assert.equals(nil, bot.prefixes["test"])
    end)

    it("subscribes to an event", function()
        local bot = Bot.new()
        local callback_called = false

        bot:on("ready", function() callback_called = true end)

        assert.equals(1, #bot.listeners["ready"])
    end)

    it("emits an event", function()
        local bot = Bot.new()
        local callback_called = false

        bot:on("ready", function() callback_called = true end)
        bot:emit("ready")

        assert.is_true(callback_called)
    end)

    it("adds a cog", function()
        local bot = Bot.new()
        local cog = { name = "test", commands = {}, listeners = {} }

        bot:add_cog(cog)

        assert.equals(1, table_count(bot.cogs))
        assert.equals(cog, bot.cogs["test"])
    end)

    it("removes a cog", function()
        local bot = Bot.new()
        local cog = { name = "test", commands = {}, listeners = {} }

        bot:add_cog(cog)
        bot:remove_cog(cog)

        assert.equals(nil, bot.cogs["test"])
    end)

    it("gets a command", function()
        local bot = Bot.new()
        local handler = function(ctx, args) return "test" end
        bot:register_command("test", handler, "!")

        local command = bot:get_command("test")

        assert.is_not_nil(command)
        assert.equals(handler, command)
        assert.equals("test", command())
    end)

    it("gets all commands", function()
        local bot = Bot.new()
        bot:register_command("test1", function(ctx, args) return "test1" end, "!")
        bot:register_command("test2", function(ctx, args) return "test2" end, "!")

        local commands = bot:get_commands()

        assert.equals(2, table_count(commands))
    end)

    it("emits an event with multiple listeners", function()
        local bot = Bot.new()
        local call_count = 0

        bot:on("test", function() call_count = call_count + 1 end)
        bot:on("test", function() call_count = call_count + 1 end)
        bot:on("test", function() call_count = call_count + 1 end)

        bot:emit("test")

        assert.equals(3, call_count)
    end)

    it("registers a command through the command shorthand", function()
        local bot = Bot.new()
        local handler = function(msg) return "pong" end

        bot:command("ping", handler)

        assert.equals(handler, bot.commands["ping"])
        assert.equals("!", bot.prefixes["ping"])
    end)

    it("builds an embed", function()
        local bot = Bot.new()
        local embed = bot:embed({ title = "hello" })

        assert.equals("hello", embed.title)
    end)

    it("registers a view through component", function()
        local bot = Bot.new()
        local view = { items = {} }

        bot:component(view)

        assert.equals(1, #bot.components)
        assert.equals(view, bot.components[1])
    end)

    describe("Bot:clear_interactions", function()
        it("empties self.interactions and self.components", function()
            local bot = Bot.new()
            bot:interaction("confirm", function() end)
            bot:component({ items = {} })

            bot:clear_interactions()

            assert.same({}, bot.interactions)
            assert.same({}, bot.components)
        end)

        it("does not touch self.commands or command_tree", function()
            local bot = Bot.new()
            bot:command("ping", function() end)
            bot.command_tree:add({ name = "ping" })

            bot:clear_interactions()

            assert.is_not_nil(bot.commands["ping"])
            assert.is_not_nil(bot.command_tree:get("ping"))
        end)

        it("returns self for chaining", function()
            local bot = Bot.new()
            assert.equals(bot, bot:clear_interactions())
        end)

        it("stops a previously registered custom_id callback from firing after clearing", function()
            local bot = Bot.new()
            local received = nil
            bot:interaction("confirm", function(interaction) received = interaction.custom_id end)

            bot:clear_interactions()
            local handled = bot:dispatch_interaction({ data = { custom_id = "confirm" } })

            assert.is_false(handled)
            assert.is_nil(received)
        end)

        it("is called automatically by Bot:connect on reconnect, clearing interactions registered beforehand", function()
            local bot = Bot.new()
            bot.token = "token"
            bot:connect()
            bot:interaction("confirm", function() end)
            bot:component({ items = {} })

            bot:connect()

            assert.same({}, bot.interactions)
            assert.same({}, bot.components)
        end)
    end)

    it("registers and dispatches an interaction callback by custom_id", function()
        local bot = Bot.new()
        local received = nil

        bot:interaction("confirm", function(interaction) received = interaction.custom_id end)
        local handled = bot:dispatch_interaction({ data = { custom_id = "confirm" } })

        assert.is_true(handled)
        assert.equals("confirm", received)
    end)

    it("returns false when dispatching an interaction with no matching callback", function()
        local bot = Bot.new()

        local handled = bot:dispatch_interaction({ data = { custom_id = "unknown" } })

        assert.is_false(handled)
    end)

    it("dispatches a realistic type 3 MESSAGE_COMPONENT payload with custom_id nested under data", function()
        local bot = Bot.new()
        local received = nil

        bot:interaction("vote_up", function(interaction) received = interaction.custom_id end)

        local handled = bot:dispatch_interaction({
            id = "int1",
            token = "tok1",
            type = 3,
            data = { custom_id = "vote_up", component_type = 2 },
        })

        assert.is_true(handled)
        assert.equals("vote_up", received)
    end)

    it("dispatches a prefix command from an incoming message", function()
        local bot = Bot.new()
        local received_content = nil

        bot:command("ping", function(msg) received_content = msg.content end)
        local handled = bot:dispatch_message({ content = "!ping" })

        assert.is_true(handled)
        assert.equals("!ping", received_content)
    end)

    it("does not dispatch a message without the command prefix", function()
        local bot = Bot.new()
        bot:command("ping", function(msg) end)

        local handled = bot:dispatch_message({ content = "ping" })

        assert.is_false(handled)
    end)

    it("does not dispatch a message with an unregistered command name", function()
        local bot = Bot.new()
        bot:command("ping", function(msg) end)

        local handled = bot:dispatch_message({ content = "!unknown" })

        assert.is_false(handled)
    end)

    it("runs registered checks before invoking a prefix command's callback", function()
        local bot = Bot.new()
        local invoked = false
        local passing_check = { name = "always", func = function() return true end }

        bot:register_command("ping", function() invoked = true end, "!", "", { passing_check })
        bot:dispatch_message({ content = "!ping" })

        assert.is_true(invoked)
    end)

    it("blocks a prefix command's callback when a check fails", function()
        local bot = Bot.new()
        local invoked = false
        local failing_check = { name = "blocked", func = function() return false end }

        bot:register_command("ping", function() invoked = true end, "!", "", { failing_check })
        bot:dispatch_message({ content = "!ping" })

        assert.is_false(invoked)
    end)

    it("enforces cooldown checks on a prefix command and emits command_error", function()
        local cooldown = require("./commands/cooldown")
        local bot = Bot.new()
        local invoke_count = 0
        local error_received = nil

        bot:on("command_error", function(_msg, err) error_received = err end)
        bot:register_command("ping", function() invoke_count = invoke_count + 1 end, "!", "", {
            cooldown.cooldown(1, 5, cooldown.BucketType.user),
        })

        local message = { content = "!ping", author = { id = "1" } }
        bot:dispatch_message(message)
        bot:dispatch_message(message)

        assert.are.equal(1, invoke_count)
        assert.is_not_nil(error_received)
        assert.are.equal("CommandOnCooldown", error_received._name)
    end)

    it("routes a component interaction to a registered View's item callback", function()
        local View = require("./ui/view")
        local Button = require("./ui/button")

        local bot = Bot.new()
        local view = View.new()
        local clicked = false
        view:add(Button.new({
            label = "Click me",
            custom_id = "click",
            callback = function() clicked = true end,
        }))
        bot:component(view)

        local handled = bot:dispatch_interaction({ data = { custom_id = "click" } })

        assert.is_true(handled)
        assert.is_true(clicked)
    end)

    it("does not route a component interaction through a stopped View", function()
        local View = require("./ui/view")
        local Button = require("./ui/button")

        local bot = Bot.new()
        local view = View.new()
        local clicked = false
        view:add(Button.new({
            label = "Click me",
            custom_id = "click",
            callback = function() clicked = true end,
        }))
        view:stop()
        bot:component(view)

        local handled = bot:dispatch_interaction({ data = { custom_id = "click" } })

        assert.is_false(handled)
        assert.is_false(clicked)
    end)

    it("falls back to Bot:interaction when no View claims the custom_id", function()
        local View = require("./ui/view")
        local Button = require("./ui/button")

        local bot = Bot.new()
        local view = View.new()
        view:add(Button.new({ label = "Other", custom_id = "other" }))
        bot:component(view)

        local received = nil
        bot:interaction("confirm", function(interaction) received = interaction.custom_id end)

        local handled = bot:dispatch_interaction({ data = { custom_id = "confirm" } })

        assert.is_true(handled)
        assert.equals("confirm", received)
    end)

    it("dispatches an autocomplete interaction through the command tree", function()
        local bot = Bot.new()
        local received_value = nil

        local cmd = bot:register_application_command("search", {
            description = "Search",
            options = { { name = "query", type = 3 } },
        })
        cmd:set_autocomplete("query", function(ctx)
            received_value = ctx.value
        end)

        local handled = bot:dispatch_interaction({
            type = 4,
            data = {
                name = "search",
                options = { { name = "query", value = "abc", focused = true } },
            },
        })

        assert.is_true(handled)
        assert.equals("abc", received_value)
    end)

    it("gives the autocomplete callback access to other options via ctx.options", function()
        local bot = Bot.new()
        local received_color = nil

        local cmd = bot:register_application_command("ac_example", {
            description = "Autocomplete example",
            options = {
                { name = "color", type = 3 },
                { name = "animal", type = 3 },
            },
        })
        cmd:set_autocomplete("animal", function(ctx)
            received_color = ctx.options["color"]
        end)

        local handled = bot:dispatch_interaction({
            type = 4,
            data = {
                name = "ac_example",
                options = {
                    { name = "color", value = "red" },
                    { name = "animal", value = "car", focused = true },
                },
            },
        })

        assert.is_true(handled)
        assert.equals("red", received_color)
    end)

    it("generate_help_text lists every registered command", function()
        local bot = Bot.new()
        bot:command("ping", function() end, "Replies with pong")
        bot:command("echo", function() end, "Echoes your message")

        local text = bot:generate_help_text()

        assert.is_not_nil(text:find("!ping"))
        assert.is_not_nil(text:find("Replies with pong"))
        assert.is_not_nil(text:find("!echo"))
    end)

    it("generate_help_text describes a single command by name", function()
        local bot = Bot.new()
        bot:command("ping", function() end, "Replies with pong")

        local text = bot:generate_help_text("ping")

        assert.is_not_nil(text:find("!ping"))
        assert.is_not_nil(text:find("Replies with pong"))
    end)

    it("generate_help_text reports an unknown command by name", function()
        local bot = Bot.new()

        local text = bot:generate_help_text("missing")

        assert.is_not_nil(text:find("No command"))
    end)

    it("register_help_command is opt-in and does not run at Bot.new", function()
        local bot = Bot.new()

        assert.is_nil(bot.commands["help"])

        bot:register_help_command()

        assert.is_not_nil(bot.commands["help"])
    end)

    it("forwards shard_ready from the client to bot's own listeners", function()
        local bot = Bot.new()
        bot.token = "token"
        bot:connect()

        local received = nil
        bot:on("shard_ready", function(payload) received = payload end)

        bot.client:emit("shard_ready", { shard_id = 0 })

        assert.is_not_nil(received)
        assert.equals(0, received.shard_id)
    end)

    it("forwards shard_error and shard_disconnect from the client", function()
        local bot = Bot.new()
        bot.token = "token"
        bot:connect()

        local error_received, disconnect_received = false, false
        bot:on("shard_error", function() error_received = true end)
        bot:on("shard_disconnect", function() disconnect_received = true end)

        bot.client:emit("shard_error", { shard_id = 0, error = "boom" })
        bot.client:emit("shard_disconnect", { shard_id = 0 })

        assert.is_true(error_received)
        assert.is_true(disconnect_received)
    end)

    it("bot.user is nil before the client has received READY", function()
        local bot = Bot.new()
        bot.token = "token"
        bot:connect()

        assert.is_nil(bot.user)
    end)

    it("bot.user reads live from the client once populated, mirrors pycord's Bot.user", function()
        local bot = Bot.new()
        bot.token = "token"
        bot:connect()

        bot.client.user = { id = "1", username = "TestBot" }

        assert.equals("TestBot", bot.user.username)
    end)

    it("bot.user is nil when the bot has never connected", function()
        local bot = Bot.new()

        assert.is_nil(bot.user)
    end)

    it("forwards voice_state_update from the client to bot's own listeners", function()
        local bot = Bot.new()
        bot.token = "token"
        bot:connect()

        local received = nil
        bot:on("voice_state_update", function(payload) received = payload end)

        bot.client:emit("voice_state_update", { guild_id = "1", channel_id = "2" })

        assert.is_not_nil(received)
        assert.equals("1", received.guild_id)
    end)

    it("forwards voice_server_update from the client to bot's own listeners", function()
        local bot = Bot.new()
        bot.token = "token"
        bot:connect()

        local received = nil
        bot:on("voice_server_update", function(payload) received = payload end)

        bot.client:emit("voice_server_update", { guild_id = "1", endpoint = "example.discord.media" })

        assert.is_not_nil(received)
        assert.equals("example.discord.media", received.endpoint)
    end)

    it("get_voice_channel_id returns nil before connect", function()
        local bot = Bot.new()
        assert.is_nil(bot:get_voice_channel_id("guild1", "user1"))
    end)

    it("get_voice_channel_id reads from the real VOICE_STATE_UPDATE dispatch path", function()
        local bot = Bot.new()
        bot.token = "token"
        bot:connect()

        -- Route through the client's real dispatch handler (registered in
        -- start_gateway), not bot.client:emit, so this exercises the same
        -- code path a live gateway would use to populate voice_states.
        bot.client.voice_states:update({
            guild_id = "guild1",
            user_id = "user1",
            channel_id = "channel1",
        })

        assert.equals("channel1", bot:get_voice_channel_id("guild1", "user1"))
    end)

    it("get_author_voice_channel_id resolves from a message's author and guild_id", function()
        local bot = Bot.new()
        bot.token = "token"
        bot:connect()

        bot.client.voice_states:update({
            guild_id = "guild1",
            user_id = "user1",
            channel_id = "channel1",
        })

        local message = { guild_id = "guild1", author = { id = "user1" } }
        assert.equals("channel1", bot:get_author_voice_channel_id(message))
    end)

    it("get_author_voice_channel_id returns nil for a DM message (no guild_id)", function()
        local bot = Bot.new()
        bot.token = "token"
        bot:connect()

        local message = { guild_id = nil, author = { id = "user1" } }
        assert.is_nil(bot:get_author_voice_channel_id(message))
    end)

    it("get_author_voice_channel_id returns nil when the author is not in voice", function()
        local bot = Bot.new()
        bot.token = "token"
        bot:connect()

        local message = { guild_id = "guild1", author = { id = "user_not_in_voice" } }
        assert.is_nil(bot:get_author_voice_channel_id(message))
    end)

    it("bridge_command registers both a prefix command and a slash command", function()
        local bot = Bot.new()
        bot:bridge_command("ping", {
            description = "Replies with pong",
            callback = function(_ctx) end,
        })

        assert.is_not_nil(bot.commands["ping"])
        assert.is_not_nil(bot.command_tree:get("ping"))
    end)

    it("bridge_command's callback receives a BridgeContext with is_app false on the prefix path", function()
        local bot = Bot.new()
        local received_is_app = nil

        bot:bridge_command("ping", {
            callback = function(ctx) received_is_app = ctx.is_app end,
        })
        bot:dispatch_message({ content = "!ping", author = { id = "1" } })

        assert.is_false(received_is_app)
    end)

    it("bridge_command's callback receives a BridgeContext with is_app true on the slash path", function()
        local bot = Bot.new()
        local received_is_app = nil

        bot:bridge_command("ping", {
            callback = function(ctx) received_is_app = ctx.is_app end,
        })
        bot:dispatch_interaction({
            type = 2,
            data = { name = "ping", options = {} },
            user = { id = "1" },
        })

        assert.is_true(received_is_app)
    end)

    it("user_command registers a USER type application command dispatched with the resolved member", function()
        local ApplicationCommand = require("./interactions/application_command")
        local bot = Bot.new()
        local received_ctx, received_member = nil, nil

        local cmd = bot:user_command({
            name = "mention",
            callback = function(ctx, member)
                received_ctx = ctx
                received_member = member
            end,
        })

        assert.equals(ApplicationCommand.TYPE_USER, cmd.type)

        bot:dispatch_interaction({
            type = 2,
            data = {
                name = "mention",
                target_id = "42",
                resolved = {
                    members = { ["42"] = { id = "42", nick = "Someone" } },
                },
            },
            user = { id = "1" },
        })

        assert.is_not_nil(received_ctx)
        assert.equals("42", received_member.id)
    end)

    it("user_command falls back to resolved.users when no member is present (DM context)", function()
        local bot = Bot.new()
        local received_member = nil

        bot:user_command({
            name = "mention",
            callback = function(_ctx, member) received_member = member end,
        })

        bot:dispatch_interaction({
            type = 2,
            data = {
                name = "mention",
                target_id = "42",
                resolved = {
                    users = { ["42"] = { id = "42", username = "someone" } },
                },
            },
            user = { id = "1" },
        })

        assert.equals("42", received_member.id)
    end)

    it("user_command requires options.name", function()
        local bot = Bot.new()
        assert.has_error(function()
            bot:user_command({ callback = function() end })
        end)
    end)

    it("message_command registers a MESSAGE type application command dispatched with the resolved message", function()
        local ApplicationCommand = require("./interactions/application_command")
        local bot = Bot.new()
        local received_message = nil

        local cmd = bot:message_command({
            name = "Show ID",
            callback = function(_ctx, message) received_message = message end,
        })

        assert.equals(ApplicationCommand.TYPE_MESSAGE, cmd.type)

        bot:dispatch_interaction({
            type = 2,
            data = {
                name = "Show ID",
                target_id = "99",
                resolved = {
                    messages = { ["99"] = { id = "99", content = "hi" } },
                },
            },
            user = { id = "1" },
        })

        assert.equals("99", received_message.id)
    end)

    it("message_command requires options.name", function()
        local bot = Bot.new()
        assert.has_error(function()
            bot:message_command({ callback = function() end })
        end)
    end)

    it("fetch_default_sounds errors when the bot has no http client", function()
        local bot = Bot.new()
        assert.has_error(function()
            bot:fetch_default_sounds()
        end)
    end)

    it("fetch_default_sounds GETs soundboard-default-sounds and returns Sound instances", function()
        local bot = Bot.new()
        bot.http = {
            get = function(_self, endpoint)
                assert.equals("/soundboard-default-sounds", endpoint)
                return { { sound_id = "1", name = "boop" } }
            end,
        }

        local sounds = bot:fetch_default_sounds()

        assert.equals(1, #sounds)
        assert.equals("boop", sounds[1].name)
        assert.is_nil(sounds[1].guild_id)
    end)

    describe("Bot:wait_for", function()
        it("fires the callback with the event's arguments once check matches", function()
            local bot = Bot.new()
            local received = nil

            bot:wait_for("message", {
                check = function(msg) return msg.content == "hello" end,
                callback = function(msg) received = msg end,
            })

            bot:emit("message", { content = "not it" })
            assert.is_nil(received)

            bot:emit("message", { content = "hello" })
            assert.is_not_nil(received)
            assert.equals("hello", received.content)
        end)

        it("does not fire the callback again after the first match", function()
            local bot = Bot.new()
            local call_count = 0

            bot:wait_for("message", {
                check = function() return true end,
                callback = function() call_count = call_count + 1 end,
            })

            bot:emit("message", { content = "one" })
            bot:emit("message", { content = "two" })

            assert.equals(1, call_count)
        end)

        it("defaults check to always matching when not given", function()
            local bot = Bot.new()
            local received = false

            bot:wait_for("ready", { callback = function() received = true end })
            bot:emit("ready")

            assert.is_true(received)
        end)

        it("removes the listener from bot.listeners once matched", function()
            local bot = Bot.new()
            bot:wait_for("message", { callback = function() end })

            assert.equals(1, #bot.listeners["message"])
            bot:emit("message", {})
            assert.equals(0, #bot.listeners["message"])
        end)

        it("the returned cancel function removes the listener early", function()
            local bot = Bot.new()
            local received = false

            local cancel = bot:wait_for("message", { callback = function() received = true end })
            cancel()
            bot:emit("message", {})

            assert.is_false(received)
            assert.equals(0, #bot.listeners["message"])
        end)

        it("does not register a timer when opts.timeout is not given", function()
            local bot = Bot.new()
            assert.has_no.errors(function()
                bot:wait_for("message", { callback = function() end })
            end)
        end)

        it("fires on_timeout with a TimeoutError when the timer elapses before a match", function()
            local original_luv = package.loaded["luv"]
            local timer_callback = nil
            package.loaded["luv"] = {
                new_timer = function()
                    return {
                        start = function(_self, _ms, _repeat, cb) timer_callback = cb end,
                        stop = function() end,
                        close = function() end,
                    }
                end,
            }

            local bot = Bot.new()
            local received_err = nil

            bot:wait_for("message", {
                check = function() return false end,
                callback = function() end,
                on_timeout = function(err) received_err = err end,
                timeout = 5,
            })

            assert.is_not_nil(timer_callback)
            timer_callback()

            assert.is_not_nil(received_err)
            assert.equals("TimeoutError", received_err._name)

            package.loaded["luv"] = original_luv
        end)

        it("does not fire on_timeout if a match already happened before the timer elapses", function()
            local original_luv = package.loaded["luv"]
            local timer_callback = nil
            local stopped = false
            package.loaded["luv"] = {
                new_timer = function()
                    return {
                        start = function(_self, _ms, _repeat, cb) timer_callback = cb end,
                        stop = function() stopped = true end,
                        close = function() end,
                    }
                end,
            }

            local bot = Bot.new()
            local timeout_fired = false

            bot:wait_for("message", {
                check = function() return true end,
                callback = function() end,
                on_timeout = function() timeout_fired = true end,
                timeout = 5,
            })

            bot:emit("message", {})
            assert.is_true(stopped)

            if timer_callback then
                timer_callback()
            end
            assert.is_false(timeout_fired)

            package.loaded["luv"] = original_luv
        end)
    end)

    describe("Bot:get_context", function()
        it("returns the raw message unchanged when no context_class is set", function()
            local bot = Bot.new()
            local message = { content = "!ping", author = { id = "1" } }

            local ctx = bot:get_context(message)

            assert.equals(message, ctx)
        end)

        it("applies self.context_class methods while still reading message fields", function()
            local bot = Bot.new()
            bot.context_class = {
                tick = function(_self) return "ticked" end,
            }
            local message = { content = "!ping", author = { id = "1" } }

            local ctx = bot:get_context(message)

            assert.equals("!ping", ctx.content)
            assert.equals("1", ctx.author.id)
            assert.equals("ticked", ctx:tick())
        end)

        it("accepts a one-off cls argument overriding self.context_class", function()
            local bot = Bot.new()
            bot.context_class = { tick = function() return "default" end }
            local message = { content = "!ping" }

            local ctx = bot:get_context(message, { tick = function() return "override" end })

            assert.equals("override", ctx:tick())
        end)

        it("dispatch_message passes the get_context result to the command callback", function()
            local bot = Bot.new()
            bot.context_class = {
                tick = function(_self) return "ticked" end,
            }
            local received_ctx = nil

            bot:command("ping", function(ctx) received_ctx = ctx end)
            bot:dispatch_message({ content = "!ping" })

            assert.is_not_nil(received_ctx)
            assert.equals("ticked", received_ctx:tick())
            assert.equals("!ping", received_ctx.content)
        end)
    end)

    describe("Bot:dispatch_message fast path", function()
        it("handles multiword register, dispatch, and unregister cleanly", function()
            local bot = Bot.new({ prefix = "!" })
            local hits = {}

            bot:register_command("group sub", function() hits[#hits + 1] = "group sub" end, "!")
            bot:register_command("group", function() hits[#hits + 1] = "group" end, "!")

            assert.is_true(bot:dispatch_message({ content = "!group sub arg" }))
            assert.same({ "group sub" }, hits)

            bot:unregister_command("group sub")
            hits = {}
            assert.is_true(bot:dispatch_message({ content = "!group sub arg" }))
            assert.same({ "group" }, hits)
        end)

        it("dispatches custom prefix commands and rejects whitespace immediately after prefix", function()
            local bot = Bot.new({ prefix = "!" })
            local hits = {}

            bot:register_command("ping", function() hits[#hits + 1] = "ping" end, "!")
            bot:register_command("alt", function() hits[#hits + 1] = "alt" end, "?")

            assert.is_false(bot:dispatch_message({ content = "! ping" }))
            assert.is_false(bot:dispatch_message({ content = "!" }))
            assert.is_true(bot:dispatch_message({ content = "?alt" }))
            assert.same({ "alt" }, hits)
        end)

        it("keeps dispatching commands registered under previous prefix after bot.prefix mutation", function()
            local bot = Bot.new({ prefix = "!" })
            local hits = 0

            bot:command("ping", function() hits = hits + 1 end)
            bot.prefix = "$"

            assert.is_true(bot:dispatch_message({ content = "!ping" }))
            assert.equals(1, hits)
        end)

        it("respects Bot-level run_checks/get_context overrides and post-registration checks mutation", function()
            local bot = Bot.new({ prefix = "!" })
            local checks = {}
            local hits = 0

            bot:register_command("guarded", function() hits = hits + 1 end, "!", "", checks)
            assert.is_true(bot:dispatch_message({ content = "!guarded" }))
            assert.equals(1, hits)

            checks[#checks + 1] = { func = function() return false end }
            assert.is_true(bot:dispatch_message({ content = "!guarded" }))
            assert.equals(1, hits)

            local orig_run_checks = Bot.run_checks
            local hook_called = false
            Bot.run_checks = function(self, name, ctx)
                hook_called = true
                return orig_run_checks(self, name, ctx)
            end
            local ok, err = pcall(function()
                bot:dispatch_message({ content = "!guarded" })
            end)
            Bot.run_checks = orig_run_checks
            assert.is_true(ok, err)
            assert.is_true(hook_called)
        end)
    end)

    describe("Bot:get_application_context", function()
        it("returns a standard SlashCommandContext when no application_context_class is set", function()
            local bot = Bot.new()
            local interaction = { id = "int1", token = "tok1", data = { name = "ping", options = {} } }

            local ctx = bot:get_application_context(interaction)

            assert.is_not_nil(ctx)
            assert.equals("int1", ctx.interaction_id)
        end)

        it("applies self.application_context_class methods on top of SlashCommandContext", function()
            local bot = Bot.new()
            bot.application_context_class = {
                success = function(_self, message) return "success: " .. message end,
            }
            local interaction = { id = "int1", token = "tok1", data = { name = "ping", options = {} } }

            local ctx = bot:get_application_context(interaction)

            assert.equals("success: done", ctx:success("done"))
        end)

        it("dispatch_interaction passes the get_application_context result to the command callback", function()
            local bot = Bot.new()
            bot.application_context_class = {
                success = function(_self, message) return "success: " .. message end,
            }
            local received_ctx = nil

            bot:register_application_command("ping", {
                description = "Ping",
                callback = function(ctx) received_ctx = ctx end,
            })
            bot:dispatch_interaction({
                type = 2,
                id = "int1",
                token = "tok1",
                data = { name = "ping", options = {} },
            })

            assert.is_not_nil(received_ctx)
            assert.equals("success: done", received_ctx:success("done"))
        end)
    end)

    describe("Bot:sync_commands", function()
        it("clears global and guild slash commands before registering them", function()
            local requests = {}
            local http = {
                get = function() return {} end,
                post = function(_, endpoint, payload)
                    table.insert(requests, { method = "POST", endpoint = endpoint, payload = payload })
                    return payload
                end,
                patch = function(_, endpoint, payload)
                    table.insert(requests, { method = "PATCH", endpoint = endpoint, payload = payload })
                    return payload
                end,
                delete = function(_, endpoint)
                    table.insert(requests, { method = "DELETE", endpoint = endpoint })
                    return {}
                end,
            }
            local bot = Bot.new()
            bot.client = {
                get_application_id = function() return "application-id" end,
            }
            bot.http = http
            bot:register_application_command("global", { description = "Global" })
            bot:register_application_command("guild", {
                description = "Guild",
                guild_ids = { "guild-id" },
            })

            bot:sync_commands()

            assert.equals("/applications/application-id/commands", requests[1].endpoint)
            assert.equals("global", requests[1].payload.name)
            assert.equals("/applications/application-id/guilds/guild-id/commands", requests[2].endpoint)
            assert.equals("guild", requests[2].payload.name)
        end)
    end)


    describe("DX improvements (Stage 1)", function()
        it("supports table constructor with named intents and options", function()
            local enums = require("./core/enums")
            local bot = Bot.new({
                intents = { "GUILDS", "GUILD_VOICE_STATES" },
                prefix = "?",
                owner_id = "999",
                auto_sync_commands = false,
                status = "dnd",
            })

            assert.equals(enums.combine_intents(enums.INTENTS.GUILDS, enums.INTENTS.GUILD_VOICE_STATES), bot.intents)
            assert.equals("?", bot.prefix)
            assert.equals("999", bot.owner_id)
            assert.is_false(bot.auto_sync_commands)
            assert.equals("dnd", bot.status)
        end)

        it("errors on unknown intent name in table constructor", function()
            assert.has_error(function()
                Bot.new({ intents = { "GUILDS", "NON_EXISTENT_INTENT" } })
            end)
        end)

        it("exposes live bot.rest and passes Bot as ctx.bot across slash, component, and autocomplete", function()
            local bot = Bot.new()
            local rest_calls = {}
            local fake_rest = {
                create_interaction_response = function(_self, id, token, payload)
                    table.insert(rest_calls, { id = id, token = token, payload = payload })
                end,
            }
            bot.client = { rest = fake_rest, application_id = "app1" }
            bot.my_service = { tag = "service-ok" }

            assert.equals(fake_rest, bot.rest)

            local slash_seen, comp_seen, ac_seen
            local cmd = bot:slash_command("info", {
                description = "Info",
                options = { { name = "q", description = "Query", type = 3, autocomplete = true } },
                callback = function(ctx)
                    slash_seen = {
                        same_bot = ctx.bot == bot,
                        same_client = ctx.client == bot.client,
                        service = ctx.bot.my_service.tag,
                        rest = ctx.bot.rest,
                    }
                    ctx:reply("ok")
                end,
            })
            cmd:set_autocomplete("q", function(ctx)
                ac_seen = {
                    same_bot = ctx.bot == bot,
                    same_client = ctx.client == bot.client,
                    service = ctx.bot.my_service.tag,
                    rest = ctx.bot.rest,
                }
                return { "alpha" }
            end)
            bot:interaction("btn_ok", function(ctx)
                comp_seen = {
                    same_bot = ctx.bot == bot,
                    same_client = ctx.client == bot.client,
                    service = ctx.bot.my_service.tag,
                    rest = ctx.bot.rest,
                }
                ctx:reply("clicked")
            end)

            bot:dispatch_interaction({
                type = 2,
                id = "i1",
                token = "t1",
                data = { name = "info", options = {} },
            })
            bot:dispatch_interaction({
                type = 4,
                id = "i2",
                token = "t2",
                data = { name = "info", options = { { name = "q", type = 3, value = "a", focused = true } } },
            })
            bot:dispatch_interaction({
                type = 3,
                id = "i3",
                token = "t3",
                data = { custom_id = "btn_ok", component_type = 2 },
            })

            assert.is_true(slash_seen.same_bot)
            assert.is_true(slash_seen.same_client)
            assert.equals("service-ok", slash_seen.service)
            assert.equals(fake_rest, slash_seen.rest)

            assert.is_true(ac_seen.same_bot)
            assert.is_true(ac_seen.same_client)
            assert.equals("service-ok", ac_seen.service)
            assert.equals(fake_rest, ac_seen.rest)

            assert.is_true(comp_seen.same_bot)
            assert.is_true(comp_seen.same_client)
            assert.equals("service-ok", comp_seen.service)
            assert.equals(fake_rest, comp_seen.rest)
            assert.equals(3, #rest_calls)
        end)

        it("matches wildcard patterns in bot:interaction and bot:add_modal with exact match priority", function()
            local bot = Bot.new()
            local calls = {}

            bot:interaction("solve:exact", function(ctx)
                table.insert(calls, { kind = "exact", id = ctx.custom_id, match = ctx.match })
            end)
            bot:interaction("solve:*", function(ctx, id)
                table.insert(calls, { kind = "wildcard", id = id, match = ctx.match, matches = ctx.matches })
            end)
            bot:interaction("ticket:*:*", function(ctx, ticket_id, action)
                table.insert(calls, { kind = "multi", ticket_id = ticket_id, action = action, matches = ctx.matches })
            end)
            bot:add_modal("bug:*", function(ctx, issue_id)
                table.insert(calls, { kind = "modal", issue_id = issue_id, match = ctx.match })
            end)

            assert.is_true(bot:dispatch_interaction({ type = 3, id = "1", token = "t", data = { custom_id = "solve:exact" } }))
            assert.is_true(bot:dispatch_interaction({ type = 3, id = "2", token = "t", data = { custom_id = "solve:42" } }))
            assert.is_true(bot:dispatch_interaction({ type = 3, id = "3", token = "t", data = { custom_id = "ticket:99:close" } }))
            assert.is_true(bot:dispatch_interaction({ type = 5, id = "4", token = "t", data = { custom_id = "bug:101" } }))
            assert.is_false(bot:dispatch_interaction({ type = 3, id = "5", token = "t", data = { custom_id = "" } }))
            assert.is_false(bot:dispatch_interaction({ type = 3, id = "6", token = "t", data = {} }))

            assert.equals("exact", calls[1].kind)
            assert.is_nil(calls[1].match)

            assert.equals("wildcard", calls[2].kind)
            assert.equals("42", calls[2].id)
            assert.equals("42", calls[2].match)
            assert.same({ "42" }, calls[2].matches)

            assert.equals("multi", calls[3].kind)
            assert.equals("99", calls[3].ticket_id)
            assert.equals("close", calls[3].action)
            assert.same({ "99", "close" }, calls[3].matches)

            assert.equals("modal", calls[4].kind)
            assert.equals("101", calls[4].issue_id)
            assert.equals("101", calls[4].match)
        end)

        it("exports expected modules and Permissions constants from init.lua", function()
            local discord = require("init")
            assert.is_table(discord.Bot)
            assert.is_table(discord.Cog)
            assert.is_table(discord.Embed)
            assert.is_table(discord.SlashGroup)
            assert.is_table(discord.checks)
            assert.is_table(discord.cooldown)
            assert.is_table(discord.tasks)
            assert.is_table(discord.pages)
            assert.equals(32, discord.Permissions.MANAGE_GUILD)
            assert.equals(8, discord.Permissions.ADMINISTRATOR)
            assert.is_table(discord.ui.View)
            assert.is_table(discord.ui.Button)
            assert.is_table(discord.ui.Select)
            assert.is_table(discord.ui.Modal)
            assert.is_table(discord.ui.FileUpload)
            assert.is_table(discord.ui.Container)
            assert.is_table(discord.ui.Label)
        end)
    end)
end)

describe("Bot callable constructor (discord.Bot)", function()
    it("preserves custom bot_index metatable (bot.user, bot.rest, bot.application_id) and isInstanceOf", function()
        local discord = require("init")
        local class = require("./core/class")

        local bot = discord.Bot({ intents = { "GUILDS", "GUILD_VOICE_STATES" }, prefix = "?" })
        assert.is_true(class.isInstanceOf(bot, discord.Bot))
        assert.equals("?", bot.prefix)
        assert.is_nil(bot.user)
        assert.is_nil(bot.rest)
        assert.is_nil(bot.application_id)

        local rest_stub = { tag = "rest-live" }
        bot.client = {
            user = { id = "u-1", username = "Lauffy" },
            rest = rest_stub,
            application_id = "app-99",
        }

        assert.equals("u-1", bot.user.id)
        assert.equals(rest_stub, bot.rest)
        assert.equals("app-99", bot.application_id)
    end)
end)
