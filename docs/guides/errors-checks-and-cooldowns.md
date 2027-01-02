# Errors, checks, and cooldowns

Prefix command exceptions (including errors raised by checks) are emitted as `command_error`; application-command callback and check exceptions are emitted as `application_command_error`.

```lua
bot:on("command_error", function(message, err)
    print("Prefix command failed:", tostring(err))
    message:reply("Command failed.")
end)

bot:on("application_command_error", function(ctx, err)
    print("Application command failed:", tostring(err))
    ctx:respond("Command failed.", { ephemeral = true })
end)
```

Component view callbacks, `Bot:interaction` callbacks, and `Bot:add_modal` callbacks are not routed through `application_command_error`. Instead, `Bot:dispatch_interaction` runs them through the coroutine pool (`lib/core/event_dispatch.lua`) and emits `event_error` with `(source, err)` where `source` is `"modal_submit"`, `"component_interaction"`, or `"interaction"`. Because `Bot:emit` returns early when no listener is registered for `"event_error"`, register a handler if you want to catch those failures:

```lua
bot:on("event_error", function(source, err)
    print(source .. " failed:", tostring(err))
end)
```

## Checks

Checks are tables with a `func(ctx)` function. Pass an array as `checks` to `register_command`, slash-command options, bridge-command options, groups, or context menus.

```lua
local checks = require("discord.lua/lib/commands/checks")

bot:slash_command("owner", {
    description = "Owner-only command",
    checks = { checks.user("123456789012345678") },
    callback = function(ctx)
        ctx:respond("Allowed")
    end,
})
```

`discord.checks` exposes the same module. Besides `user`, it provides `owner`, `admin`, `staff`, `mod`, `guild`, `guild_only`, `has_permissions`, `bot`, `raw`, and `Check(name, fn)`. A false return suppresses the callback.

- `checks.owner()` compares the author ID against `bot.owner_id` (set directly or via `discord.Bot({ owner_id = "..." })`).
- `Bot:get_member` and `Bot:get_role` delegate to `Client:get_member` and `Client:get_role` (backed by `MemberStore` and `RoleStore`). However, `lib/commands/checks.lua` checks `ctx.bot.members` and `ctx.bot.roles` instead of `ctx.bot.client.members` and `ctx.bot.client.roles`, so `admin`, `staff`, and `mod` currently fall back to 1-argument cross-guild lookups (`get_member(author_id)` and `get_role(role_id)`) instead of scoping to `guild_id`.
- On prefix commands without a custom `bot.context_class`, `ctx` is a raw `Message`, which has no `bot`, `has_permissions`, or `member_permissions` fields. That causes `owner`, `admin`, `staff`, `mod`, `bot`, and `has_permissions` checks to return `false` unless you supply a custom context class (`SlashCommandContext` always sets `ctx.bot`; for `bridge_command`, prefix checks run on `self:get_context(message)` before `BridgeContext` is created, and `BridgeContext.bot` is `nil` on the prefix path unless `context_class` provides `bot`).

## Cooldowns

`discord.cooldown` (`lib/commands/cooldown.lua`) provides check tables that raise `CommandOnCooldown` (a subclass of `DiscordException` with `retry_after` in seconds) when a command exceeds its rate limit:

```lua
local cooldown = discord.cooldown

bot:slash_command("daily", {
    description = "Claim a daily reward",
    checks = { cooldown.cooldown(1, 60, cooldown.BucketType.user) },
    callback = function(ctx)
        ctx:respond("Claimed!")
    end,
})

bot:on("application_command_error", function(ctx, err)
    if err.retry_after then
        ctx:respond(string.format("Try again in %.1fs.", err.retry_after), { ephemeral = true })
    else
        ctx:respond("Command failed.", { ephemeral = true })
    end
end)
```

- `cooldown.cooldown(rate, per, bucket_type)` allows `rate` calls per `per` seconds. `bucket_type` defaults to `BucketType.user`.
- `cooldown.dynamic_cooldown(callback, bucket_type)` calls `callback(ctx)` per invocation; return a `Cooldown.new(rate, per)` instance, or `nil` to bypass the cooldown.
- Implemented `BucketType` keys are `default`, `user`, `guild`, `channel`, and `member`.

The public exception base types are in `lib/core/errors.lua`. Their concrete messages and fields are documented in [Enums, errors, and utilities](../api/enums-errors-and-utilities.md).
