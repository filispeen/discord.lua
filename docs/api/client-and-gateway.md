# Client and gateway

`Bot.client` is a `Client` after `Bot:connect` or `Bot:run`. Its lower-level APIs are intended for integrations and APIs not wrapped by `Bot`.

## Lifecycle and events

### `Client:start_gateway()` / `Client:stop_gateway()`

Starts or stops the `ShardManager`. `start_gateway` registers the repository's supported gateway dispatch handlers and begins automatic sharding.

### `Client:on(event, callback)` / `Client:once(event, callback)` / `Client:off(event, callback)`

Manage Client listeners using copy-on-write listener arrays (matching `lib/core/emitter.lua`). `on` and `once` return `self`; `off` removes the matching callback. `emit(event, ...)` (aliased as `dispatch`) runs listeners through the bounded coroutine pool (`lib/core/event_dispatch.lua`, `MAX_POOL = 64`), forwarding listener errors to `error` listeners or `stderr`. Internally, `Bot:connect()` uses `Client:_on_sync` for forwarded events to avoid an extra intermediate coroutine.

### `Client:get_application_id()`

Resolves and caches the current application ID for command synchronization.

### `Client:change_presence(opts)`

Sends a gateway presence update. `opts.status` defaults to `"online"` (and maps `"offline"` to Discord's wire value `"invisible"`); `opts.activity` must be an activity instance with `to_dict`; optional `opts.shard_id` updates a single shard. Raises before `start_gateway()`.

## Cache helpers

### `Client:get_channel(channel_id)`

Checks `ChannelStore` first and falls back to `GET /channels/{id}` when not cached. Returns a `Channel` model whose `.guild` is a minimal `{ id = guild_id }` stand-in, or `nil` if unavailable.

### `Client:get_voice_channel_id(guild_id, user_id)`

Returns the cached channel ID from voice state or `nil`.

### Other getters

- `Client:get_guild(id)` — checks `self.guilds[id]`, falls back to REST, caches, and returns a `Guild` model.
- `Client:get_user(id)` — fetches a raw user payload over REST (`nil` when no HTTP client exists).
- `Client:get_member(guild_id[, user_id])` / `Client:get_cached_member(guild_id, user_id)` / `Client:get_guild_members(guild_id)` — return cached raw member payloads (`get_member` scans all cached guilds when `user_id` is omitted).
- `Client:get_role(guild_id[, role_id])` / `Client:get_cached_role(guild_id, role_id)` / `Client:get_guild_roles(guild_id)` — return cached raw role payloads (`get_role` scans all cached guilds when `role_id` is omitted).
- `Client:get_cached_message(channel_id, message_id)` — returns a cached `Message` model or `nil`.
- `Client:get_voice_state(guild_id, user_id)` — returns the cached voice state table or `nil`.

### Cache stores

All gateway stores default to `max_entries = 10000`:

- `ChannelStore` (`lib/cache/channel_store.lua`) uses O(1) FIFO eviction (`lru = false` in `lib/cache/store.lua`).
- `MessageStore` (`lib/cache/message_store.lua`), `MemberStore` (`lib/cache/member_store.lua`), and `RoleStore` (`lib/cache/role_store.lua`) use two-level maps (`by_channel` or `by_guild`) with O(1) doubly-linked FIFO eviction queues and no composite string keys.
- `VoiceStateStore` (`lib/cache/voice_state_store.lua`) uses O(1) LRU eviction (`lru = true` in `lib/cache/store.lua`).

These stores are internal state populated from gateway events; prefer the getters and models above where possible.

## Application and REST helpers

The client exposes REST-backed helpers for applications, application emojis, role connection metadata, SKUs and entitlements (`fetch_skus()`, `fetch_entitlements(opts)`, `fetch_entitlement(entitlement_id)`, `iter_entitlements(opts)`, `create_test_entitlement(...)`, `fetch_subscription(sku_id, subscription_id)`), templates, widgets, and other model operations. They require an HTTP client and raise when called before setup.

### `Client:fetch_entitlement(entitlement_id)`

Fetches a single entitlement via `GET /applications/{application_id}/entitlements/{entitlement_id}` and returns a typed `Entitlement` model with `self.http` attached. `entitlement_id` must be a non-empty string or finite integer without `/`, `?`, `#`, `%`, `\`, whitespace, or control characters (`lib/core/validation.lua`).

## Gateway dispatches

`Client:start_gateway` emits lower-snake-case events for its explicitly wired Discord dispatches. Typed models are emitted for `message_create`, `message_update`, `user_update`, `automod_rule_*`, `stage_instance_*`, `guild_soundboard_sound_{create,update,delete}`, `audit_log_entry_create`, `entitlement_*`, and `subscription_*`. Most other events (including `guild_create`, `guild_update`, `guild_emojis_update`, `guild_stickers_update`, and `guild_soundboard_sounds_update`) emit raw Discord event data while updating internal caches.

See [Events](../guides/events.md) and [Sharding](../guides/sharding.md).
