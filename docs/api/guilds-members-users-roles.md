# Guilds, members, users, and roles

## Member timeouts

`Member.communication_disabled_until` is Discord's ISO8601 timestamp, or `nil` when no timeout applies. `member:timeout(until[, reason])` accepts an ISO8601 string or Unix timestamp; `member:remove_timeout([reason])` clears it. Both use `PATCH /guilds/{guild.id}/members/{member.id}` with the audit-log reason. Discord caps timeouts at 28 days and rejects guild owners or administrators.

## `Guild`

Guild models carry Discord guild data plus attached HTTP/client references where created from REST or caches.

### `Guild:fetch_scheduled_event(event_id[, with_user_count])`

Fetches and returns a `ScheduledEvent`. `with_user_count` defaults to true. Raises without an HTTP client.

### `Guild:create_scheduled_event(opts)`

Creates and returns a `ScheduledEvent`.

| Required field | Description |
|---|---|
| `opts.name` | Event name. |
| `opts.start_time` | Scheduled start time accepted by Discord. |
| `opts.channel_id` or `opts.location` | Voice/stage channel or external-event location. |

Optional fields include `end_time`, `description`, `privacy_level`, `entity_type`, and `reason`. Raises when required values or HTTP are absent.

### `Guild:search_messages(opts)`

Searches guild messages via `GET /guilds/{guild.id}/messages/search`. Accepts all Discord v10 search query parameters, including scalar filters (`limit`, `offset`, `max_id`, `min_id`, `slop`, `content`, `mention_everyone`, `pinned`, `sort_by`, `sort_order`, `include_nsfw`) and repeatable array filters (`channel_id`, `author_type`, `author_id`, `mentions`, `mentions_role_id`, `replied_to_user_id`, `replied_to_message_id`, `has`, `embed_type`, `embed_provider`, `link_hostname`, `attachment_filename`, `attachment_extension`). Use `enums.SEARCH_SORT_BY` (`TIMESTAMP`, `RELEVANCE`) and `enums.SEARCH_SORT_ORDER` (`ASC`, `DESC`) for sorting options.

When Discord returns HTTP `202` (`code = 110000`, or `retry_after` without `messages`), the method waits `retry_after` seconds and retries up to `opts.max_index_retries` (finite non-negative integer, default `3`) while `opts.wait_for_index` is not `false`. If indexing is still in progress after retries or `wait_for_index = false`, it returns `{ indexing = true, documents_indexed = ..., retry_after = ..., total_results = 0, doing_deep_historical_index = false, messages = {}, groups = {}, threads = {}, members = {} }`. On `200 OK`, it returns `{ messages, groups, threads, members, total_results, doing_deep_historical_index, documents_indexed, indexing = false }` with typed `Message` and `Thread` models.

Guild also exposes REST-backed automod, channel, role, emoji, sticker, soundboard, template, widget, integration, stage-instance, welcome-screen, and scheduled-event operations implemented in its source.

## `Member`

### `Member:has_role(role)`

Returns true when one of the member's role entries has the same `id` or `name` as `role`.

### `Member:get_role_id(role)`

Returns the matching role ID or `nil`.

Member fields include `user`, `roles`, `joined_at`, `deaf`, `mute`, `pending`, `nick`, and `communication_disabled_until` (`json.null` is normalized to `nil`). Note that `has_role` and `get_role_id` compare `r.id` and `r.name`, so they expect `self.roles` entries to be role tables rather than raw snowflake strings from gateway payloads. Gateway caches store raw member payloads instead of `Member` wrappers.

## `User`

`User` fields include `id`, `username`, `discriminator`, `global_name`, `avatar`, `avatar_asset`, `bot`, `system`, `mfa_enabled`, `locale`, `verified`, `email`, `flags`, `premium_type`, `accent_color`, `banner`, `banner_asset`, `primary_guild`, and `collectibles`.

### `User:get_display_name()`

Returns `username` for bot users, otherwise `username .. "#" .. discriminator`.

## Roles and permissions

Role and permission models are used by guild/cache and REST APIs. `Role` exposes `id`, `name`, `color`, `colour` (a `Colour` instance), `hoist`, `mentionable`, `permissions`, `position`, `managed`, `icon`, `emoji`, and `get_rgb()`. `Bot:get_role(guild_id, role_id)` delegates to `Client:get_role(guild_id, role_id)`, which returns the cached raw role payload from `RoleStore` (or scans all cached guilds when `role_id` is omitted) and returns `nil` only when no client exists or the role is not cached.

`discord.Permissions` exposes the permission wrapper and flag constants, and `lib/models/permission.lua` contains bit/permission helpers.
