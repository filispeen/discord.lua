# Messages and channels

## `Message`

Gateway `message_create` callbacks receive a `Message` model (constructed with the shared `Message` metatable). `timestamp` and `edited_timestamp` are parsed to integer Unix epoch seconds via a pure-integer ISO-8601 parser (`days_from_civil`, ignoring fractional seconds and avoiding regex and libc timezone locks). `flags` stores the raw bitfield and `flag_set` wraps it in `MessageFlags`.

### `Message:reply(content[, opts])`

Posts a message to the current message's channel. Sets `message_reference` automatically when `opts.message_reference` is omitted and `self.id` is present.

### `Message:edit(content[, opts])`

Edits this message.

For both methods, `content` may be a string or a payload table. `opts` can supply fields such as `embeds`, `components`, `allowed_mentions`, and `files`; when files are present, the client builds attachment metadata via `Multipart.with_attachments` and sends multipart HTTP.

### `Message:delete([reason])`

Deletes the message, sending optional `reason` as `X-Audit-Log-Reason`.

### Reactions and other helpers

The model maintains a `reactions` array from gateway events and exposes `add_reaction(emoji)`, `remove_reaction(emoji[, user_id])`, `clear_reaction(emoji)`, `clear_reactions()`, `get_reaction_users(emoji[, opts])`, `iter_reaction_users(emoji[, opts])`, `pin([reason])`, `unpin([reason])`, `mentions_user(user_id)`, `mentions_role(role_id)`, `create_thread(opts)`, `end_poll()`, and `get_poll_answer_voters(answer_id[, opts])`.

All HTTP mutation and fetch methods raise when the message has no HTTP client attached.

## `Channel`

`Channel` models expose fields such as `id`, `type`, `name`, `parent_id`, `position`, `topic`, `nsfw`, `flags`, and an optional `guild`.

### `Channel:get_type_name()` / `Channel:is_voice()` / `Channel:is_thread()` / `Channel:is_forum()`

`get_type_name()` returns a readable name for Discord channel types (`text`, `private`, `voice`, `group`, `category`, `announcement`, `announcement_thread`, `public_thread`, `private_thread`, `stage_voice`, `directory`, `forum`, `media`, or `unknown`). `is_voice()` matches types `2` and `13`; `is_thread()` matches `10`/`11`/`12`; `is_forum()` matches `15`/`16`.

### `Channel:connect(client)`

Creates a `VoiceClient` for a voice or stage channel and starts the voice-state update. Returns the client or raises when the channel is not voice-capable, has no guild, or no `client` is supplied.

### `Channel:send_soundboard_sound(sound)`

Posts a soundboard sound in a voice channel. Raises if the channel is not voice, no HTTP client exists, or no sound is supplied.

### `Channel:create_invite(opts)` / `Channel:create_thread(opts)`

Create REST resources for this channel. Without `opts.message_id`, `create_thread` defaults `type` to `12` (private thread); with `opts.message_id`, it starts a public thread from that message. Additional channel helpers include `edit(opts)`, `create_forum_post(opts)`, `fetch_archived_threads(opts)`, `iter_archived_threads(opts)`, `create_webhook(opts)`, `fetch_webhooks()`, `follow(webhook_channel_id[, reason])`, `create_instance(opts)`, and `fetch_instance()`.

## Threads

Thread models and gateway events are exposed separately from ordinary channel dispatches. `thread_create`, `thread_update`, `thread_delete`, and `thread_list_sync` update the channel cache.

## Discord API v10 threads, forums, and media

Channel IDs follow Discord v10: announcement/public/private threads are `10`/`11`/`12`; forum and media are `15`/`16`. `Channel:is_thread()` and `Thread:is_thread()` use these IDs. `Channel:create_thread(opts)` supports audit-log `reason`; `Guild:fetch_active_threads()` wraps active results as `Thread` models.

Forum/media fields include `available_tags`, `default_reaction_emoji`, `default_sort_order`, `default_forum_layout`, and `default_thread_rate_limit_per_user`. Use `channel:create_forum_post({ name = "Topic", content = "First", applied_tags = { tag_id } })`; the returned thread has its first message at `.message`. Use `channel:edit(opts)` and `thread:edit({ applied_tags = ... })` to update forum metadata and post tags.

## Message forwarding

Forwarded messages expose `message_reference` and `message_snapshots`; each snapshot `.message` is a `Message` model with attachments, embeds, components, stickers, and mentions. Send with `source:forward(target_channel_or_id[, opts])`, which returns the resulting `Message` model. Discord permits only eligible readable messages; polls, calls, and activities cannot be forwarded.
