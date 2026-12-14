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

`discord.option` provides concise constructors for Discord application command options:

- `option.string(name, description[, opts])` (`min`/`max` map to `min_length`/`max_length`)
- `option.int` / `option.integer`, `option.number` (`min`/`max` map to `min_value`/`max_value`)
- `option.bool` / `option.boolean`, `option.user`, `option.channel` (`channel_types`), `option.role`, `option.mentionable`, `option.attachment`

`choices` accepts shorthand strings/numbers (`{ "low", "high" }`) or full `{ name, value, name_localizations }` tables.

### Loading, unloading, and hot-reloading cogs

```lua
bot:add_cog(my_cog)           -- register a single cog
bot:load_cogs("./cogs")       -- auto-load all *.lua files (skips _*.lua), supports both discord.cog and { setup = fn }
bot:reload_cog("Music")       -- hot-reload from disk with atomic rollback if the new file fails
bot:remove_cog("Music")       -- remove only Music's commands, groups, listeners, components, modals, and stop its tasks
```

`remove_cog`, `reload_cog`, and `unload_extension` track resource ownership per cog/extension so unloading one module never removes commands, listeners, views, or tasks owned by sibling cogs or the root bot.

## Legacy cogs (`Cog.new`)

`discord.Cog.new(name)` remains fully supported. Methods named `command_<name>` become prefix commands and methods named `on_<event>` become Bot listeners.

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

If `setup` raises an error, all commands, listeners, interactions, views, and tasks registered by that extension are rolled back and the module is cleared from `package.loaded`.

## Repeating tasks

`discord.tasks` (`lib/ext/tasks.lua`) exports `tasks.loop`. It accepts a callback plus interval options (`seconds`, `minutes`, or `hours`), or an absolute `time` string/table. Returned loops support `start`, `stop`, `cancel`, `change_interval`, lifecycle hooks, and retry exception matchers.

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
