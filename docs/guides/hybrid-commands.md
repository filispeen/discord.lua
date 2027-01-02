# Hybrid commands

`Bot:bridge_command` registers the same callback as a prefix command and a slash command. Its callback receives a `BridgeContext`, not a raw `Message` or a `SlashCommandContext`.

```lua
bot:bridge_command("ping", {
    description = "Reply with Pong!",
    callback = function(ctx)
        ctx:respond("Pong!")
    end,
})
```

The prefix invocation is `!ping` (or `bot.prefix .. "ping"`); the other is `/ping` after command synchronization.

`BridgeContext.is_app` distinguishes the source. `BridgeContext` exposes `author`, `guild`, `channel`, and `args` on both paths, while `bot` is populated on slash invocations and copied from `source.bot` on prefix invocations (so it is `nil` unless a custom `bot.context_class` sets it). `ctx:respond` (aliased as `ctx:reply`) uses `Message:reply` for prefix invocations. For slash invocations it sends the initial interaction response, then edits the original response on later calls. `ctx:defer(opts)` returns `nil` as a no-op for prefix commands and sends a deferred interaction response (accepting `opts.ephemeral` and `opts.flags`) for slash commands, marking the context responded so the next `ctx:respond` edits the deferred reply.

## Options and follow-ups

`options.description` and `options.checks` apply to both the prefix and slash halves. `options.options`, `options.guild_ids`, `name_localizations`, `description_localizations`, `default_member_permissions`, `integration_types`, `contexts`, and `nsfw` are forwarded to the slash half (`handler` is not forwarded). On the prefix path, `BridgeContext.new` populates `ctx.args` by splitting `message.content` on whitespace and dropping only the first token, without mapping arguments by option name or type; for a `BridgeGroup` subcommand like `!admin status foo`, `ctx.args[1]` is `"status"` and `ctx.args[2]` is `"foo"`. Parse `ctx.args` or `ctx._source.content` yourself when prefix and slash commands share arguments.

```lua
bot:bridge_command("status", {
    description = "Show the current status",
    callback = function(ctx)
        ctx:respond("Working…")
        ctx.followup:send("Done")
    end,
})
```

For an app interaction, `followup:send` creates a follow-up webhook message and returns the raw REST response (not a `Message` wrapper). For a prefix invocation, it falls back to `Message:reply`.

## Bridge groups

`Bot:bridge_group(name, options)` returns a `BridgeGroup` and forwards `options.guild_ids` and `options.checks` to its `SlashCommandGroup`. Register both prefix and slash subcommands through `group:command`:

```lua
local admin = bot:bridge_group("admin", {
    description = "Administration",
})

admin:command("status", {
    description = "Show status",
    callback = function(ctx)
        ctx:respond("OK")
    end,
})
```

This exposes `!admin status` and `/admin status`, sharing `options.description` and `options.checks` across both sides. A bare prefix group callback is only registered when `options.callback` and `invoke_without_command = true` are set (sharing `options.checks`); use `group:map_to(name)` to expose that callback as a slash subcommand, since slash groups themselves cannot be invoked. `map_to` takes only `name` and errors if the group has no `options.callback`.
