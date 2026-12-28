# Components and views

Views collect interactive items and serialize them with `View:to_components()`. A view does not itself register a callback; add it with `Bot:component(view)`, or route individual custom IDs with `Bot:interaction(custom_id, callback)`.

## Safe lifecycle for the current implementation

`Bot:connect()` clears registered views and custom-ID callbacks. Register them on `ready`, after `run(token)` connects:

```lua
local discord = require("discord.lua")
local View = require("discord.lua/lib/ui/view")
local Button = require("discord.lua/lib/ui/button")

local token = assert(os.getenv("DISCORD_TOKEN"), "DISCORD_TOKEN is required")
local bot = discord.Bot(discord.enums.INTENTS.GUILDS)

local view = View.new({ timeout = 30000 })
view:add(Button.new({
    custom_id = "hello",
    label = "Hello",
    style = "primary",
}))

bot:on("ready", function()
    bot:interaction("hello", function(ctx)
        ctx:update("Hello from a button")
    end)
    bot:component(view)
end)

bot:slash_command("button", {
    description = "Show a button",
    callback = function(ctx)
        ctx:respond("Press it", { components = view:to_components() })
    end,
})

bot:run(token)
```

`Bot:run()` invokes `clear_interactions()` through `connect()`, so register component handlers after that step.

## View items

`View.new({ timeout = milliseconds })` owns its items. Use `view:add(item)`, `view:remove(item_or_custom_id)`, `view:find_item(custom_id)`, `view:has_v2()`, `view:clear()`, and `view:stop()`.

The callback dispatcher first searches active views for an item with the interaction custom ID (recursing into `ActionRow`, `Section.accessory`, `Container`, `Collapsible`, and `OverflowMenu` groups) and invokes `item.callback(ctx)` when present; it then falls back to the callback registered with `Bot:interaction`.

Button, select, input, modal, and Components v2 items (including `ColorPicker`, `FileUpload` with `file_types`, `Thumbnail` with `size`, `Collapsible`, `OverflowMenu`, and `MenuActionItem`) are exported on `discord.ui` and available under `discord.lua/lib/ui/`. Each item has `to_component()`; `View:to_components()` returns the payload shape accepted by interaction response options. When sending a V2 `View` through `SlashCommandContext` or `ComponentContext` (`opts.view`), `IS_COMPONENTS_V2` (`32768`) is set automatically whenever `view:has_v2()` returns `true`; when passing raw `components`, set `flags = 32768` manually.

Use Discord's [message components documentation](https://docs.discord.com/developers/components/overview) for protocol limits and component types not enforced by this library.
