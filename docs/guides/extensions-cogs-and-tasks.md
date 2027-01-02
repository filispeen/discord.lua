# Extensions, cogs, and tasks

## Declarative cogs (`discord.cog`)

`discord.cog(name, spec)` defines a self-contained module with slash commands, groups/subgroups, context menu commands, prefix commands, event listeners, component/modal handlers, and repeating tasks. Every handler receives `self` (the cog table, with `self.bot` attached on `add_cog`).

```lua
-- cogs/music.lua
local discord = require("discord.lua")
local opt = discord.option

return discord.cog("Music", {
    guild_ids = { "123456789012345678" }, -- shared default for all commands in this cog
    checks = { discord.checks.guild_only() },

    setup = function(self, bot)
        self.queue = {}
    end,

    teardown = function(self, bot)
        self.queue = nil
    end,

    slash = {
        play = {
            description = "Play a track",
            options = {
                opt.string("query", "Track name or URL", { required = true }),
                opt.int("volume", "Volume percent", { min = 0, max = 100 }),
            },
            autocomplete = {
                -- Automatically sets autocomplete = true on the copied "query" option
                query = function(self, ctx)
                    return { { name = "Lo-Fi Beats", value = "lofi" } }
                end,
            },
            run = function(self, ctx)
                ctx:defer()
                ctx:reply("Queued: " .. ctx:require_arg("query"))
            end,
        },
        about = {
            description = "Global command inside a guild-scoped cog",
            guild_ids = false, -- explicitly opt out of cog-level guild_ids
            run = function(self, ctx)
                ctx:reply("Music cog v1", { ephemeral = true })
            end,
        },
    },

    groups = {
        queue = {
            description = "Queue management",
            commands = {
                clear = {
                    description = "Clear the queue",
                    permissions = discord.Permissions.MANAGE_GUILD,
                    run = function(self, ctx)
                        self.queue = {}
                        ctx:reply("Queue cleared.")
                    end,
                },
            },
            subgroups = {
                filter = {
                    description = "Audio filters",
                    commands = {
                        bass = {
                            description = "Toggle bass boost",
                            run = function(self, ctx)
                                ctx:reply("Bass boost toggled.")
                            end,
                        },
                    },
                },
            },
        },
    },

    components = {
        ["music:skip:*"] = function(self, ctx)
            ctx:reply("Skipped track " .. tostring(ctx.match))
        end,
    },

    modals = {
        ["music:playlist:*"] = function(self, ctx)
            ctx:reply("Saved playlist " .. tostring(ctx.match), { ephemeral = true })
        end,
    },

    events = {
        ready = {
            once = true,
            run = function(self)
                print(self.name .. " ready")
            end,
        },
    },

    tasks = {
        cleanup = {
            minutes = 5,
            run = function(self)
                -- runs every 5 minutes; automatically stopped on remove_cog
            end,
        },
    },
})
```

### Option builders (`discord.option`)

`discord.option` provides constructors for Discord application command options:

- `option.string(name, description[, opts])` (`min`/`max` map to `min_length`/`max_length`)
- `option.int` / `option.integer`, `option.number` (`min`/`max` map to `min_value`/`max_value`)
- `option.bool` / `option.boolean`, `option.user`, `option.channel` (`channel_types`), `option.role`, `option.mentionable`, `option.attachment` (`file_types`, 1 to 10 entries: `"image"`, `"video"`, `"audio"`, or dot-prefixed extensions like `".pdf"`)

`choices` accepts shorthand strings/numbers (`{ "low", "high" }`) or full `{ name, value, name_localizations }` tables. `choices` cannot be combined with `autocomplete = true`.

Cog-level `checks` are merged onto top-level `slash`, `groups`, `commands`, `user_commands`, and `message_commands`. Subcommands and subgroup subcommands inherit their group's checks at dispatch time via `SlashCommandGroup:collect_checks`.

### Loading, unloading, and hot-reloading cogs

```lua
bot:add_cog(my_cog)           -- register a single cog
bot:load_cogs("./cogs")       -- auto-load all *.lua files in sorted order (skips _*.lua); supports discord.cog, Cog.new, and { setup = fn }
bot:reload_cog("Music")       -- hot-reload from disk (only for cogs loaded via load_cogs) with rollback if the new file fails
bot:remove_cog("Music")       -- remove only Music's commands, groups, listeners, components, modals, wait_for waits, and stop its tasks
```

`remove_cog`, `reload_cog`, and `unload_extension` track resource ownership per cog/extension so unloading one module does not remove commands, listeners, views, `wait_for` cleanups, or tasks owned by sibling cogs or the root bot.

## Legacy cogs (`Cog.new`)

`discord.Cog.new(name)` still works. Methods named `command_<name>` become prefix commands and methods named `on_<event>` become Bot listeners.

```lua
local discord = require("discord.lua")
local greetings = discord.Cog.new("greetings")

function greetings.command_hi(message)
    message:reply("Hi")
end

function greetings.on_ready()
    print("Cog ready")
end

bot:add_cog(greetings)
```

## Extensions

An extension is a Lua module returning a table with `setup(bot)`. `setup` may return a cleanup function; a module-level `teardown(bot)` takes precedence when unloading.

```lua
-- my_extension.lua
return {
    setup = function(bot)
        bot:command("hello", function(message)
            message:reply("Hello")
        end)

        return function(_bot)
            -- release extension-owned resources
        end
    end,
}
```

```lua
bot:load_extension("my_extension")
bot:reload_extension("my_extension")
bot:unload_extension("my_extension")
```

If `setup` raises an error, all commands, listeners, interactions, views, `wait_for` cleanups, and tasks registered by that extension are rolled back and the module is cleared from `package.loaded`. `reload_extension` unloads the current extension before loading the replacement, so a failed reload leaves the extension unloaded.

## Repeating tasks

`discord.tasks` (`lib/ext/tasks.lua`) exports `tasks.loop`. Call it as `tasks.loop(callback, opts)` or curried as `tasks.loop(opts)(callback)`. It accepts interval options (`seconds`, `minutes`, or `hours`) or a local-time `time` string (`"HH:MM[:SS]"`), `{ hour, minute, second }` table, or non-empty list of times.

Returned loops support:

- `start(...)` (runs `before_loop` immediately, schedules the first iteration with delay `0`, and forwards `...` to the callback), `stop()`, `cancel()`, and `change_interval(opts)`.
- Lifecycle hooks: `before_loop(fn)`, `after_loop(fn)` (receives `was_cancelled`), and `error(fn)`.
- Retry handling: `reconnect` defaults to `true`, with exponential backoff (`backoff = 1`, `max_backoff = 300`). `add_exception_type(...)` and `clear_exception_types()` accept string substrings, error tables/metatables, or predicate functions; when none are set, any error is retried while `reconnect` is true.

```lua
local discord = require("discord.lua")

local heartbeat = discord.tasks.loop(function()
    print("tick")
end, { minutes = 1 })

heartbeat:error(function(err)
    print("Task failed:", err)
end)

heartbeat:start()
```
