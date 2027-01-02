# Enums, errors, and utilities

## `discord.enums`

### `INTENTS`

Name-to-bit table containing:

`GUILDS`, `GUILD_MEMBERS`, `GUILD_MODERATION`, `GUILD_EMOJIS_AND_STICKERS`, `GUILD_INTEGRATIONS`, `GUILD_WEBHOOKS`, `GUILD_INVITES`, `GUILD_VOICE_STATES`, `GUILD_PRESENCES`, `GUILD_MESSAGES`, `GUILD_MESSAGE_REACTIONS`, `GUILD_MESSAGE_TYPING`, `DIRECT_MESSAGES`, `DIRECT_MESSAGE_REACTIONS`, `DIRECT_MESSAGE_TYPING`, `MESSAGE_CONTENT`, `GUILD_SCHEDULED_EVENTS`, `AUTO_MODERATION_CONFIGURATION`, `AUTO_MODERATION_EXECUTION`, `GUILD_MESSAGE_POLLS`, and `DIRECT_MESSAGE_POLLS`.

### `combine_intents(...)`

Returns the bitwise OR of numeric intent values.

### `default_intents()` / `all_intents()`

Return non-privileged intents or every defined intent. Privileged values are `GUILD_MEMBERS`, `GUILD_PRESENCES`, and `MESSAGE_CONTENT`.

### `OPTION_TYPE`

Slash option constants: `SUB_COMMAND`, `SUB_COMMAND_GROUP`, `STRING`, `INTEGER`, `BOOLEAN`, `USER`, `CHANNEL`, `ROLE`, `MENTIONABLE`, `NUMBER`, and `ATTACHMENT`.

### `ACTIVITY_TYPE`

Activity constants: `PLAYING`, `STREAMING`, `LISTENING`, `WATCHING`, `CUSTOM`, and `COMPETING`.

### Other enum tables

`discord.enums` also defines `CHANNEL_TYPE`, `APPLICATION_INTEGRATION_TYPE`, `INTERACTION_CONTEXT`, `COMPONENT_TYPE`, `THUMBNAIL_SIZE`, `MENU_ACTION_ITEM_STYLE`, `SEARCH_SORT_BY` (`TIMESTAMP`, `RELEVANCE`), `SEARCH_SORT_ORDER` (`ASC`, `DESC`), and `PRIVILEGED_INTENTS`.

## Errors

`lib/core/errors.lua` defines `DiscordException`, `HTTPException`, `RateLimited`, `GatewayError`, `NotFound`, `Forbidden`, and `TimeoutError`. `lib/commands/cooldown.lua` defines `CommandOnCooldown.new(retry_after)` (subclassing `DiscordException`), whose `retry_after` property is seconds and whose string form includes the retry duration.

The code raises Lua errors rather than returning a uniform result object for many invalid states. Use `pcall` at integration boundaries, and use Bot command-error events for dispatched callbacks.

## JSON

`lib/core/json_compat.lua` delegates to `lib/core/fast_json.lua`, a pure-Lua byte-indexed encoder and decoder that optionally uses LuaJIT's `string.buffer` when available (borrowing and returning the buffer so reentrant `__tojson` calls and concurrent coroutines stay isolated).

- Re-exports the exact `null` sentinel from luvit's `json` (or `dkjson` fallback), preserving identity checks against `require("json").null`.
- Delegates `encode(value, state)` calls with a non-nil `state` to the underlying `json`/`dkjson` encoder for option compatibility.
- Caps nesting depth at `512` and honors `__tojson` metamethods.
- Caveat: `decode()` returns plain Lua tables without attaching `__jsontype` metatables, so `decode("{}")` round-trips through `encode()` as `"[]"`.

## Tasks

`tasks.loop(callback, opts)` and `tasks.loop(opts)(callback)` create repeating `Loop` objects. Options support positive `seconds`, `minutes`, or `hours`; `time` accepts `HH:MM[:SS]`, `{ hour, minute, second }`, or a non-empty list; `count`, `reconnect`, `retry_exceptions`, `backoff` (default `1`), and `max_backoff` (default `300`) are also accepted.

`Loop` methods include `start`, `stop`, `cancel`, `is_running`, `failed`, `current_loop`, `next_iteration`, `change_interval`, `before_loop`, `after_loop`, `error`, `add_exception_type`, and `clear_exception_types`.
