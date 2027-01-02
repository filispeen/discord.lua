# First bot

Create `bot.lua`:

```lua
local discord = require("discord.lua")

local intents = discord.enums.combine_intents(
    discord.enums.INTENTS.GUILDS,
    discord.enums.INTENTS.GUILD_MESSAGES,
    discord.enums.INTENTS.MESSAGE_CONTENT
)

local bot = discord(intents)

bot:on("ready", function()
    print("Connected as " .. bot.user.username)
end)

bot:command("ping", function(message)
    message:reply("Pong!")
end, "Reply with Pong!")

bot:run(assert(os.getenv("DISCORD_TOKEN"), "DISCORD_TOKEN is required"))
```

Enable the Message Content privileged intent in the Discord Developer Portal so the bot can read `message.content` in servers.

Run it with a token supplied by the environment:

```sh
DISCORD_TOKEN=your-token luvit bot.lua
```

On PowerShell:

```powershell
$env:DISCORD_TOKEN = 'your-token'
luvit bot.lua
```

By default (when `bot.context_class` is `nil`), the `ping` callback receives the gateway [`Message`](../api/messages-and-channels.md#message) directly and can call `Message:reply`.

For a slash-only bot, start with [Slash commands](../guides/slash-commands.md); it does not need Message Content access.
