# Bot

`Bot` is the high-level entry point for gateway lifecycle, commands, and Bot-level event listeners.

## Root exports

`require("discord.lua")` exports the main API surface directly:

- `Bot`, `enums`, `Permissions` (with flag constants such as `discord.Permissions.MANAGE_GUILD`)
- `cog` (declarative cog builder), `Cog` (legacy cog class), `option` (slash option builders)
- `Embed`, `SlashGroup`, `checks`, `cooldown`, `tasks`, `pages`
- `Asset`, `Colour` (aliased as `Color`), `PartialEmoji`, `AllowedMentions`, `Flags`
- `ui` (`View`, `ActionRow`, `Button`, `Select`, `Modal`, `InputText`, `Checkbox`, `CheckboxGroup`, `RadioGroup`, `ColorPicker`, `File`, `FileUpload`, `Container`, `Section`, `TextDisplay`, `Thumbnail`, `Separator`, `MediaGallery`, `Label`, `Collapsible`, `OverflowMenu`, `MenuActionItem`)

Calling `discord(...)` directly invokes `Bot.new(intents, ratelimiter)`.

## Construction

### `discord.Bot(opts)` / `Bot.new(opts)`

Accepts an options table or the positional signature `Bot.new(intents, ratelimiter)`.

```lua
local discord = require("discord.lua")

local bot = discord.Bot({
    intents = { "GUILDS", "GUILD_VOICE_STATES" }, -- array of intent names/bits or numeric bitmask
    prefix = "!",
    owner_id = "123456789012345678",
    auto_sync_commands = true,
})
```

| Field | Description |
|---|---|
| `intents` | Optional numeric gateway intent bitfield or array of intent names or numeric bits (e.g. `{ "GUILDS", "GUILD_MESSAGES" }`). |
| `ratelimiter` | Optional table stored on `bot.ratelimiter`. Note: `Client:_create_http()` currently creates a fresh `ratelimiter.Manager.new()` during `connect()`, overriding this field. |
| `prefix` | Default command prefix (defaults to `"!"`). |
| `owner_id` | Optional bot owner user ID. |
| `auto_sync_commands` | Whether to sync application commands automatically on the first `ready` event (defaults to `true`). |
| `status`, `activity` | Optional initial presence sent with `IDENTIFY`. |

### Live properties

- `bot.user` — live getter delegating to `bot.client.user` (`nil` before `READY`).
- `bot.rest` — live getter delegating to `bot.client.rest` (`nil` before `connect`/`run`).
- `bot.application_id` — live getter delegating to `bot.client.application_id` (`nil` until resolved).

## Lifecycle

### `Bot:connect()`

Creates the underlying `Client`, HTTP client, and event wiring after `run(token)` has supplied a token. Returns `self`. It does not start the gateway.

If `bot.client` already exists (for example, when reconnecting in a hot-reload flow), `connect()` calls `clear_interactions()` first so prior view, interaction, and modal handlers do not stack. Initial `connect()` leaves handlers registered beforehand intact.

Forwarded gateway events (`message_create`, `voice_state_update`, `voice_server_update`, and shard/guild/channel/thread/etc. dispatches) bind through `Client:_on_sync` to avoid spawning an extra intermediate coroutine. `interaction_create` binds through `Client:on` so yielding interaction handlers run on pooled coroutines.

### `Bot:run(token)`

Requires and stores `token`, calls `connect`, starts the gateway, and returns `self`. Errors raised while connecting or starting are re-raised.

### `Bot:sync_commands()`

Synchronizes the current application command tree. Returns the command-tree sync result.

Raises an error before `connect`, or when no application ID can be resolved.

### `Bot:change_presence(opts)`

Delegates live presence changes to the underlying client. `opts` is passed through to `Client:change_presence`.

Raises an error before `connect` or `run`.

## Events

### `Bot:on(event, callback)`

Registers `callback` for a Bot event using copy-on-write listener arrays and returns `self`.

### `Bot:on_message(callback)`

Registers a `message_create` callback and returns `self`. The callback receives every gateway `Message`, including command messages.

### `Bot:wait_for(event_name, opts)`

Installs a temporary listener and returns `cancel()`. `opts.check` defaults to a function returning true; `opts.callback` runs when it passes. `opts.timeout` is seconds (converted with `math.floor(opts.timeout * 1000)` ms), and `opts.on_timeout` receives a `TimeoutError`. If neither `luv` nor `uv` is available when `opts.timeout` is set, accessing `uv.new_timer` raises an error.

### `Bot:emit(event, ...)`

Runs registered Bot listeners via the bounded coroutine pool (`lib/core/event_dispatch.lua`, `MAX_POOL = 64`) and returns `self`. Listener errors are passed to `event_error` (or `error`) listeners, or written to `stderr` (note: if a `wait_for` on `event_error` cleans up the last listener, the leftover empty table bypasses `error` fallback and writes to `stderr`). This is primarily useful when integrating a custom event source.

## Prefix commands

### `Bot:command(name, callback[, description])`

Registers a prefix command with the current `bot.prefix`; returns `self`. `callback` receives a `Message` unless `context_class` is configured.

### `Bot:register_command(name, callback, prefix[, description[, checks]])`

Registers a prefix command unless that name already exists. `checks` is an array of tables containing `func(ctx)`. Does not return `self`.

### `Bot:unregister_command(name)`

Removes the prefix command and associated metadata, then recomputes internal multiword and custom-prefix dispatch flags.

### `Bot:dispatch_message(message[, async])`

Parses and runs a prefix command from `message`, ignoring bot authors. Supports custom per-command prefixes and two-word `"group sub"` commands (used by `Bot:bridge_group`), taking a fast path that skips `get_context` and `run_checks` when no `context_class`, checks, or method overrides are active. Runs synchronously when `async` is falsy or on the pooled coroutine dispatcher when `async` is truthy (`connect()` passes `true`). Emits `command_error` on failure and returns `true` if a command matched.

### `Bot:register_help_command()`

Registers a `help` prefix command and returns `self`.

### `Bot:generate_help_text([command_name])`

Returns help text for one registered command or for all prefix commands, sorted by name.

## Context helpers

### `Bot:get_context(message[, class])`

Returns `message` by default. If a context class/table is provided directly or through `bot.context_class`, returns a forwarding wrapper whose methods come from that table.

### `Bot:get_application_context(interaction[, class])`

Creates the slash/application context with `ctx.bot` pointing to the `Bot` instance and `ctx.client` pointing to the underlying `Client`. Both `SlashCommandContext` and `ComponentContext` expose `ctx.interaction`, `ctx.author`, `ctx.member`, `ctx.member_permissions`, `ctx.guild` (minimal `{ id = guild_id }` stand-in for guild interactions, `nil` for DMs), `ctx:has_permissions(perm)`, and state-aware `ctx:reply(content, opts)` (automatically choosing `respond`, `edit`, or `send_followup` based on whether `defer`/`respond` was already called).

### `Bot:get_channel(channel_id)` / `Bot:get_user(user_id)` / `Bot:get_member(guild_id, user_id)` / `Bot:get_role(guild_id, role_id)`

Delegate to the current client (or `self.http` for `get_user` if `rest` is unset). `get_channel` returns a `Channel` model (cache first, REST fallback) or `nil` before a client exists. `get_user` fetches a raw user payload via REST (`nil` when no HTTP client exists). `get_member` and `get_role` read cached raw payloads from `MemberStore` and `RoleStore` (`nil` before a client exists or on cache miss).

### `Bot:get_voice_channel_id(guild_id, user_id)`

Returns the cached voice channel ID or `nil`. Requires `GUILD_VOICE_STATES` and observed gateway events.

### `Bot:get_author_voice_channel_id(message)`

Returns the message author's cached voice channel ID, or `nil` in a DM or when the state is unavailable.

## Messages and models

### `Bot:embed(data)`

Returns a new `Embed`.

### `Bot:edit_message(guild_id, channel_id, message_id, payload)`

Edits a channel message. `guild_id` is accepted but is not part of the HTTP route. Raises before a connected HTTP client exists.

### `Bot:fetch_default_sounds()`

Fetches Discord default soundboard sounds and returns an array of `Sound` models. Raises before an HTTP client exists.

## Components and modals

### `Bot:component(view)`

Registers a `View` for custom-ID dispatch and returns `self`.

### `Bot:interaction(custom_id, callback)`

Registers `callback(ctx, ...)` for an exact `custom_id` or a wildcard pattern containing `*` (for example `"ticket:close:*"`, capturing matched segments into `ctx.matches` and the first capture into `ctx.match`). Exact matches take precedence over wildcard patterns, and active view items take precedence over both. Passing `nil` as `callback` removes the handler.

### `Bot:add_modal(modal_or_id[, callback])`

Registers a `Modal` instance or a `custom_id` (exact or wildcard `*` pattern) with a submit callback.

### `Bot:clear_interactions()`

Clears all views, exact and wildcard `interactions`, and exact and wildcard `modals` (along with their owner tracking tables), without touching `commands` or `command_tree`. Returns `self`. `connect()` calls it automatically when reconnecting an existing client; see [Components and views](../guides/components-and-views.md).

## Extensions and cogs

`add_cog(cog)`, `remove_cog(name_or_cog)`, `reload_cog(name)`, `load_cogs(dir)`, `load_extension(name)`, `unload_extension(name)`, and `reload_extension(name)` are described in [Extensions, cogs, and tasks](../guides/extensions-cogs-and-tasks.md).
