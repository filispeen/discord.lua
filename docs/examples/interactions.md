# Interactions

Register component handlers once before `bot:run(token)` or guarded inside `ready` so gateway reconnects do not append duplicate views to `bot.components`. Initial `Bot:connect()` keeps handlers registered before connecting; subsequent reconnects call `clear_interactions()`.

```lua
local discord = require("discord.lua")
local View = discord.ui.View
local Button = discord.ui.Button

local token = assert(os.getenv("DISCORD_TOKEN"), "DISCORD_TOKEN is required")
local bot = discord.Bot(discord.enums.INTENTS.GUILDS)

local view = View.new({ timeout = 60000 })
view:add(Button.new({
    custom_id = "counter_increment",
    label = "Increment",
    style = "primary",
}))

local count = 0
local registered = false
bot:on("ready", function()
    if registered then
        return
    end
    registered = true
    bot:interaction("counter_increment", function(ctx)
        count = count + 1
        ctx:update("Count: " .. count, { components = view:to_components() })
    end)
    bot:component(view)
end)

bot:slash_command("counter", {
    description = "Show a counter button",
    callback = function(ctx)
        ctx:respond("Count: 0", { components = view:to_components() })
    end,
})

bot:on("application_command_error", function(ctx, err)
    print("Slash command error:", tostring(err))
    ctx:respond("Could not process the command.", { ephemeral = true })
end)

bot:on("event_error", function(event, err)
    print("Event error (" .. tostring(event) .. "):", tostring(err))
end)

bot:run(token)
```

`application_command_error` only catches errors from application commands such as `/counter`. Errors inside `bot:interaction(...)` callbacks emit `event_error` with `("interaction", err)`, and errors inside `View` item callbacks emit `event_error` with `("component_interaction", err)`. Because the button above has no `callback` field, dispatch falls through to `bot:interaction("counter_increment", ...)`; `bot:component(view)` is still useful to start the view timeout.
