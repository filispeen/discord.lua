# Configuration

## Constructing a bot

The package module and the class constructor accept the same arguments: an intents bitfield or an options table, plus an optional `ratelimiter` table.

```lua
local discord = require("discord.lua")

-- Package-call form
local bot = discord(intents)

-- Equivalent class form
local bot2 = discord.Bot(intents)

-- Options-table form (intents accepts a bitfield or an array of intent names)
local bot3 = discord({
    intents = { "guilds", "guild_messages", "message_content" },
    prefix = "!",
    auto_sync_commands = true,
})

bot:run(assert(os.getenv("DISCORD_TOKEN"), "DISCORD_TOKEN is required"))
```

The options table supports `intents`, `prefix`, `owner_id`, `auto_sync_commands`, `status`, `activity`, and `ratelimiter`. `Bot:run(token)` requires the token, connects the HTTP client, and starts the gateway loop.

## Intents

Pass a bitfield made with `discord.enums.combine_intents`:

```lua
local intents = discord.enums.combine_intents(
    discord.enums.INTENTS.GUILDS,
    discord.enums.INTENTS.GUILD_MESSAGES,
    discord.enums.INTENTS.MESSAGE_CONTENT
)

local bot = discord(intents)
```

If you omit `intents`, `Client.new` falls back to `discord.enums.default_intents()`, which excludes the privileged `GUILD_MEMBERS`, `GUILD_PRESENCES`, and `MESSAGE_CONTENT` flags. `discord.enums.all_intents()` includes every defined flag.

Enable any privileged intent used by your bot in the Discord Developer Portal as well. Prefix parsing reads `message.content`, so it requires `MESSAGE_CONTENT`; normal server messages also require `GUILD_MESSAGES`. Voice-channel lookup requires `GUILD_VOICE_STATES`.

## Prefix and command synchronization

The default prefix is `!`; set `bot.prefix` before dispatching messages. Application commands are synchronized automatically on the first `ready` event after each `Bot:connect()` because `bot.auto_sync_commands` defaults to `true`. Set it to `false` if you want to skip automatic syncing or call [`Bot:sync_commands`](../api/bot.md#botsync_commands) manually after connecting.

## Presence

Set `bot.status` and `bot.activity` (or pass them in the options table) before `run()` or `connect()` for the initial gateway presence. After the gateway has started (for example, inside a `ready` handler after `bot:run()`), use `bot:change_presence(opts)`. Calling `change_presence` before `start_gateway()` raises an error. The activity object must implement `to_dict`; activity constructors live in `lib/models/activity.lua` and are not exported by the package entry point.
