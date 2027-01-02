# Slash commands

Register an application command with `Bot:slash_command`. Commands are synchronized automatically once on the first gateway `ready` event (before `Bot` emits its own `ready` event) unless `auto_sync_commands` is set to `false`. `CommandTree:sync` diffs each global and guild scope against Discord, creating missing commands, patching changed ones, and deleting removed ones while keeping unchanged command IDs.

```lua
local OPTION = discord.enums.OPTION_TYPE

bot:slash_command("echo", {
    description = "Repeat text",
    options = {
        {
            name = "text",
            description = "Text to repeat",
            type = OPTION.STRING,
            required = true,
        },
    },
    callback = function(ctx)
        ctx:respond(ctx:require_arg("text"))
    end,
})
```

Each option needs a non-empty string `name` and numeric `type`. `ApplicationCommand:to_dict()` serializes `type`, `name`, `name_localizations`, `description`, `description_localizations`, `required`, `choices`, `autocomplete`, `channel_types`, `file_types`, `min_value`, `max_value`, `min_length`, `max_length`, and nested `options`. You can also build option tables with `discord.option` (for example `discord.option.string("text", "Text to repeat", { required = true })`); `discord.option.attachment` validates `file_types` as 1 to 10 entries (`"image"`, `"video"`, `"audio"`, or dot-prefixed extensions like `".pdf"`), whereas raw option tables pass `file_types` through as given. Top-level command options also accept `name_localizations`, `description_localizations`, `default_member_permissions`, `integration_types`, `contexts`, `nsfw`, `handler`, `checks`, and `guild_ids`.

Use `ctx:get_arg(name, default)` for optional values and `ctx:require_arg(name)` for required values.

## Guild-scoped commands

Use `guild_ids` to synchronize a command into specific guilds instead of globally:

```lua
bot:slash_command("debug", {
    description = "Development command",
    guild_ids = { "123456789012345678" },
    callback = function(ctx)
        ctx:respond("OK")
    end,
})
```

## Autocomplete

`Bot:slash_command` returns an `ApplicationCommand`. Attach an autocomplete callback to an option name; `to_dict()` automatically sets `autocomplete = true` on that option when serializing:

```lua
local command = bot:slash_command("search", {
    description = "Search an item",
    options = {
        { name = "query", description = "Search term", type = OPTION.STRING, required = true },
    },
    callback = function(ctx)
        ctx:respond("Submitted")
    end,
})

command:set_autocomplete("query", function(ctx)
    return {
        { name = "first", value = "first" },
        { name = "second", value = "second" },
    }
end)
```

The callback receives an `AutocompleteContext` with `ctx.value` (the partial value currently typed into the focused option), `ctx.options` (a flat `name -> value` table of options provided so far, including inside subcommands/subgroups), `ctx.command`, `ctx.interaction`, `ctx.bot`, and `ctx.client`. If you return a table without calling `ctx:respond(choices)` first, `CommandTree:dispatch_autocomplete` sends it automatically; both `{ name = ..., value = ... }` tables and bare strings/numbers are accepted. Keep returned choices within Discord's 25-choice limit. For static lists or dynamic generators, `lib/interactions/autocomplete.lua` provides `basic_autocomplete(source)`, which filters case-insensitively against `ctx.value` and caps results at 25 items.

## Responses

The initial `ctx:respond` or `ctx:reply` call must acknowledge the interaction within Discord's three-second window. `ctx:reply` is state-aware: it responds on the first call, edits after `ctx:defer()` (or sends a follow-up when switching from an ephemeral defer to `ephemeral = false`), and sends a follow-up once already responded. Use `ctx:defer()` followed by `ctx:edit(...)` for slower work, then use follow-up methods as needed. Details are in [Interactions and responses](interactions-and-responses.md).
