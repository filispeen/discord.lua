# Command groups and context menus

## Slash command groups

Construct a `SlashCommandGroup` (also exposed as `discord.SlashGroup`) and register it on the bot:

```lua
local SlashCommandGroup = require("discord.lua/lib/interactions/slash_command_group")

local math = SlashCommandGroup.new("math", "Math operations")

math:command("add", "Add two numbers", function(ctx)
    ctx:respond("Use options in your command definition")
end)

bot:register_slash_command_group(math)
```

Pass an optional fourth `cmd_options` table to `group:command(name, description, callback, cmd_options)` for `options`, `checks`, `name_localizations`, `description_localizations`, `default_member_permissions`, `integration_types`, `contexts`, `nsfw`, and `handler`. `group:create_subgroup(name, description, options)` creates one nested subgroup level (inheriting `guild_ids` when `options.guild_ids` is omitted); Discord does not support deeper nesting. `group:command` always copies `self.guild_ids` onto the subcommand.

When resolving a subcommand, `CommandTree:resolve` runs group checks first, then subgroup checks, then the subcommand's own checks. Autocomplete also works on options inside subcommands and subgroup subcommands.

## Context menus

User and message context-menu commands use the same application-command sync path:

```lua
bot:user_command({
    name = "Show ID",
    callback = function(ctx, user)
        ctx:respond("User ID: " .. user.id, { ephemeral = true })
    end,
})

bot:message_command({
    name = "Quote",
    callback = function(ctx, message)
        ctx:respond(message.content)
    end,
})
```

`options.name` is required for both `user_command` and `message_command`. The second callback parameter is the resolved target supplied by the interaction:

- For user commands, `ctx.target_user` comes from `interaction.data.resolved`. When both a guild member and user object are present, they are merged into one table (with member fields winning on key collision) and `merged.user` holds the raw user object; otherwise it is whichever one is present.
- For message commands, `ctx.target_message` is the raw resolved message payload from `interaction.data.resolved.messages[target_id]`.

Both accept `guild_ids`, `checks`, `name_localizations`, `default_member_permissions`, `integration_types`, `contexts`, `nsfw`, and `handler`.

`CommandTree:add` rejects registrations that share the same `name`, `type`, and overlapping scope (both global, or sharing at least one `guild_id`).
