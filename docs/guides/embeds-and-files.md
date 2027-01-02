# Embeds and files

Create embeds with `bot:embed(data)` or the underlying `Embed.new(data)` API.

```lua
local embed = bot:embed({ title = "Build" })
    :set_description("Succeeded")
    :with_color(discord.Colour.green())
    :with_field("Duration", "12 seconds", true)

bot:command("build", function(message)
    message:reply("", { embeds = { embed:to_dict() } })
end)
```

`SlashCommandContext` and `ComponentContext` call `embed:to_dict()` automatically for `opts.embeds`, whereas `Message:reply` sends the table as-is, so call `embed:to_dict()` there. Always pass a list even for one embed: `embeds = { embed:to_dict() }`.

`Embed.new(data)` defaults `type` to `"rich"`, `color` to `0`, `fields` to `{}`, and `pinned` to `false`. `attachments`, `mentions`, `mention_roles`, and `mention_channels` are left `nil` unless provided in `data`. `Embed:to_dict()` omits `fields` when it is empty.

## Files

Message replies, edits, and interaction responses accept `opts.files` as an array. The library builds multipart payloads when the array is present. Use the model file constructor; `discord.ui.File` is a Components v2 display item, not an upload.

```lua
local File = require("discord.lua/lib/models/file")

ctx:respond("Attached", {
    files = {
        File.from_bytes("contents", "report.txt", {
            content_type = "text/plain",
        }),
    },
})
```

Use `AllowedMentions` when a message payload needs explicit mention parsing controls. See the [model reference](../api/embeds-assets-and-mentions.md).
