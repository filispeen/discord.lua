# Events

Register Bot events with `bot:on(name, callback)`. `Bot` forwards a selected set of client events and runs `dispatch_message` for prefix commands before emitting `message_create`. On the first gateway `ready` event, `Bot` also runs `sync_commands()` (when `auto_sync_commands` is true) before emitting its own `ready` event.

```lua
bot:on("ready", function()
    print("The gateway is ready")
end)

bot:on("message_create", function(message)
    print(message.content)
end)
```

`bot:on_message(callback)` is an alias for `bot:on("message_create", callback)`. It observes every message seen by the gateway, including messages that match a prefix command.

## Dispatch model

`Bot:emit` and `Client:emit` run user listeners in a bounded coroutine pool (`MAX_POOL = 64` in `lib/core/event_dispatch.lua`) so callbacks that yield do not block the WebSocket read loop. Internally, `Bot:connect()` hooks into `Client` with `Client:_on_sync`, which runs the forwarding wrapper synchronously to avoid spawning an extra coroutine before your listeners. Lower-level objects such as `Shard` use the separate synchronous copy-on-write emitter in `lib/core/emitter.lua`.

Errors raised inside regular `Bot` listeners are passed to `event_error` listeners if any are registered, falling back to `error` listeners and then `io.stderr` (note: if a `wait_for` on `event_error` cleans up the last listener, the leftover empty table bypasses `error` fallback and writes to `io.stderr`).

## Common Bot events

| Event | Callback arguments |
|---|---|
| `ready` | none |
| `message_create` | `Message` |
| `command_error` | source `Message`, error value |
| `application_command_error` | `SlashCommandContext`, error value |
| `event_error` | event/source name string, error value |
| `voice_state_update` | raw gateway payload |
| `voice_server_update` | raw gateway payload |
| `shard_ready` | `shard_id`, `shard` |
| `shard_error` | `shard_id`, `shard`, `error` |
| `shard_disconnect` | `shard_id`, `shard`, `event` (`{ code, reason }`) |

Note that `Client` drops the `ready_payload` argument emitted by `ShardManager:on_shard_ready`, so `Bot` and `Client` `shard_ready` listeners receive `(shard_id, shard)`.

The underlying client forwards additional gateway dispatches, including message updates/deletes, reactions, member/role/channel/thread events, scheduled events, automod, soundboard, entitlement, and subscription events. Their names are lower snake case, for example `guild_member_add`, `thread_create`, and `message_poll_vote_add`; payload shape follows the code path in `Client:start_gateway` and is usually raw Discord data (including `guild_create`, `guild_update`, and `guild_delete`) unless that handler constructs a model. Update events such as `message_update`, `presence_update`, `guild_member_update`, `guild_role_update`, `thread_update`, `user_update`, `automod_rule_update`, `stage_instance_update`, `guild_soundboard_sound_update`, `entitlement_update`, and `subscription_update` emit `(old, new)` pairs, where `old` may be `nil` if uncached.

`Bot:dispatch_interaction` emits `event_error` with source `"modal_submit"`, `"component_interaction"`, or `"interaction"` when a modal, view component, or `Bot:interaction` callback fails. Because `Bot:emit` returns early when no `event_error` listener is attached, register `bot:on("event_error", ...)` if you want to capture those errors.

## Wait for one event

`Bot:wait_for` installs a temporary listener and returns a cancellation function:

```lua
local cancel = bot:wait_for("message_create", {
    check = function(message)
        return message.content == "confirm"
    end,
    timeout = 30,
    callback = function(message)
        message:reply("Confirmed")
    end,
    on_timeout = function(err)
        print(err.message)
    end,
})

-- Call cancel() if this wait is no longer needed.
```

`timeout` is in seconds and schedules a timer through `lib/core/luv_compat.lua` (checking `package.loaded["mock_luv"]`, then `luv`, then `uv`); if neither `luv` nor `uv` is available, accessing `uv.new_timer` raises an error. Timeout handlers receive a `TimeoutError`. When `wait_for` is created while a cog or extension is loading, its cleanup function is tracked and called automatically on unload.

If the listener removed on match, timeout, or `cancel()` was the last listener for that event name, `cleanup()` leaves `bot.listeners[event_name]` as `{}` rather than `nil`. `Bot:emit` treats an empty table as having no listeners.
