# Prefix commands

`Bot:command(name, callback, description)` registers a command under `bot.prefix` (default `"!"`, also configurable via `discord.Bot({ prefix = "?" })`) and returns `self`.

```lua
bot.prefix = "?"

bot:command("ping", function(message)
    message:reply("Pong!")
end, "Reply with Pong!")
```

This command responds to `?ping`.

## Matching behavior

`Bot:dispatch_message` ignores messages where `message.author.bot` is truthy or `message.content` is not a string. When no multiword commands are registered and the default prefix matches, whitespace right after the prefix (such as `! ping`) does not match, and only the first whitespace-delimited token is checked against `bot.commands`. When any multiword command is registered (for example `"admin status"` from `Bot:bridge_group`), or when matching a command with a custom prefix from `register_command`, the dispatcher checks a two-word match (`"first second"`) before falling back to a single-word match.

From the gateway, `Bot:connect()` calls `self:dispatch_message(message, true)`, so command callbacks run in the pooled coroutine dispatcher (`lib/core/event_dispatch.lua`).

## Callback object

The callback receives a [`Message`](../api/messages-and-channels.md#message) by default, not a command context. When `bot.context_class` is `nil`, the command has no checks, and neither `get_context` nor `run_checks` has been overridden, `dispatch_message` takes a fast path that invokes the callback directly with the `Message` and skips `get_context` and `run_checks`. The library does not parse positional arguments for prefix commands, so read and parse `message.content` yourself if needed.

```lua
bot:command("say", function(message)
    local text = message.content:match("^%S+%s+(.+)$")
    if text then
        message:reply(text)
    end
end)
```

### Custom prefix context

Set `bot.context_class` to a table before messages are dispatched. The object passed to the callback (and to any registered checks) forwards unresolved field reads and writes to the original message, while methods on your table become available. You can also pass a one-off table to `bot:get_context(message, cls)`.

```lua
local Context = {}

function Context:tick()
    return self:reply("✓")
end

bot.context_class = Context

bot:command("done", function(ctx)
    ctx:tick()
end)
```

## Checks and command errors

`bot:register_command(name, callback, prefix, description, checks)` accepts a custom `prefix` and a fifth `checks` argument; the shorthand `command` does not. Duplicate registrations for an existing `name` are ignored. Each check is a table with `func(ctx)`. A false return stops the callback; a raised error produces `command_error` with `(message, err)`.

```lua
local checks = require("discord.lua/lib/commands/checks")

bot:register_command("private", function(message)
    message:reply("Allowed")
end, bot.prefix, "Owner command", { checks.user("your-user-id") })
```

`discord.checks` exposes the same module. See [Errors, checks, and cooldowns](errors-checks-and-cooldowns.md) for the available helpers and caveats about `ctx.bot` on raw `Message` objects.

## Help command

`bot:register_help_command()` adds `help` under `bot.prefix` (for example `!help` or `?help`). It uses descriptions from registered prefix commands, accepts an optional command name (`!help ping`), and is not enabled automatically.
