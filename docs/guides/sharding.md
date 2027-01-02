# Sharding

`Client:start_gateway()` constructs a `ShardManager` and starts it. The manager requests `/gateway/bot`, uses Discord's returned recommended shard count, and limits concurrent shard starts to the session-start `max_concurrency` value.

No `Bot` option sets an explicit shard count in the current public API. `ShardManager.new(client, max_concurrency)` accepts an optional `max_concurrency` cap (clamped to Discord's `session_start_limit.max_concurrency`), though `Client:start_gateway()` invokes it with no second argument.

```lua
bot:on("shard_ready", function(shard_id, shard)
    print("Shard ready: " .. shard_id)
end)

bot:on("shard_error", function(shard_id, shard, err)
    print("Shard error on " .. shard_id .. ": " .. tostring(err))
end)

bot:on("shard_disconnect", function(shard_id, shard, event)
    print("Shard disconnected: " .. shard_id)
end)
```

`ready` fires once every shard in the manager has reported ready. `Client:emit` passes positional arguments to shard listeners and `Bot` forwards them verbatim, matching `examples/sharded_bot.lua`. Call `bot.client:stop_gateway()` to stop the active manager.
