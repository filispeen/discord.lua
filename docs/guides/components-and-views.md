# Components and views

Views collect interactive items and serialize them with `View:to_components()`. A view does not itself register a callback; add it with `Bot:component(view)`, or route individual custom IDs with `Bot:interaction(custom_id, callback)`.

## Registration lifecycle

If `Bot:connect()` is called again on a bot that already has `self.client` (for example during a hot-reload in the same process), it calls `clear_interactions()`, clearing registered views, modals, and `Bot:interaction` callbacks. On the initial `Bot:run(token)`, `self.client` is `nil`, so `clear_interactions()` is skipped. Register component handlers before `run(token)` so gateway reconnects (which emit `ready` again) do not add duplicate `Bot:component(view)` entries:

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

bot:interaction("hello", function(ctx)
    ctx:update("Hello from a button")
end)
bot:component(view)

bot:slash_command("button", {
    description = "Show a button",
    callback = function(ctx)
        ctx:respond("Press it", { components = view:to_components() })
    end,
})

bot:run(token)
```

If you call `bot:clear_interactions()` manually or call `bot:connect()` again on an existing client, re-register your views, modals, and custom-ID callbacks afterward.

## View items

`View.new({ timeout = milliseconds })` owns its items. Use `view:add(item)`, `view:remove(item_or_custom_id)`, `view:find_item(custom_id)`, `view:has_v2()`, `view:clear()`, `view:timeout(ms)`, `view:start_timeout()`, and `view:stop()`. `Bot:component(view)` calls `view:start_timeout()` automatically.

For non-V2 items (and items without `type == "action_row"`), `view:add(item)` and `item:set_row(row)` require `row` to be an integer from `0` through `4` (floats and `NaN` are rejected). You can also assign `item.row` directly to another integer in `0..4` before `view:to_components()`; note that `to_components()` does not re-validate mutated `row` values and ignores rows outside `0..4`.

For component interactions, the dispatcher searches active (non-stopped) views first (recursing into `ActionRow`, `Section.accessory`, `Label.component`, `Container`, `Collapsible`, and `OverflowMenu` groups) and invokes `item.callback(ctx)` when present; it then checks exact `Bot:interaction` callbacks, followed by wildcard `Bot:interaction` patterns. For modal submissions (`interaction.type == 5`), it checks exact and wildcard `Bot:add_modal` handlers first, then exact and wildcard `Bot:interaction` handlers.

Button, select, input, modal, and Components v2 items (including `ColorPicker`, `FileUpload` with `file_types`, `Thumbnail` with `size`, `Collapsible`, `OverflowMenu`, and `MenuActionItem`) are exported on `discord.ui` and available under `discord.lua/lib/ui/` (the base `Item` class is only under `discord.lua/lib/ui/item`). Each item has `to_component()`; `View:to_components()` returns the payload shape accepted by interaction response options. When sending a V2 `View` through `SlashCommandContext` or `ComponentContext` (`opts.view`), `IS_COMPONENTS_V2` (`32768`) is set automatically whenever `view:has_v2()` returns `true`; when passing raw `components`, set `flags = 32768` manually.

Use Discord's [message components documentation](https://docs.discord.com/developers/components/overview) for protocol limits and component types not enforced by this library.
