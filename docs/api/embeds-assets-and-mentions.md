# Embeds, assets, and mentions

## `Embed`

### `Embed.new([data])` / `Embed.create()`

Create an embed. `data` can include `title`, `type` (defaults to `"rich"`), `url`, `description`, `color` (defaults to `0`, also stored as a `Colour` instance at `colour`), `timestamp`, `footer`, `image`, `thumbnail`, `author`, `fields` (defaults to `{}`), `provider`, `video`, `pinned` (defaults to `false`), `webhook_id`, `attachments`, `mentions`, `mention_roles`, and `mention_channels`.

The `attachments`, `mentions`, `mention_roles`, and `mention_channels` fields pass through `data.*` directly (`nil` when omitted) instead of allocating empty tables.

### Builder methods

| Method | Return |
|---|---|
| `with_author(name[, url, icon_url, color])` | embed |
| `with_thumbnail(url[, color])` | embed |
| `with_image(url[, color])` | embed |
| `with_video(url[, color])` | embed |
| `with_provider(name[, url, image_url, color])` | embed |
| `with_footer(text[, icon_url, color])` | embed |
| `with_timestamp()` | embed |
| `with_field(name, value[, inline])` | embed |
| `with_fields(fields)` | embed |
| `with_color(color)` | embed |
| `set_title(title[, url, color])` | embed |
| `set_description(desc[, color])` | embed |

`to_dict()` returns the Discord embed payload table (omitting `fields` when empty), and `to_json()` encodes it via `lib/core/json_compat.lua`. `color` may be a number or a `Colour` object with a `value` field.

## `Colour` / `Color`

The package exports both spellings for the same class.

### `Colour.new(value)`

Creates a colour from an integer between `0` and `0xFFFFFF`; raises outside that range.

### `Colour.from_rgb(r, g, b)` / `Colour.from_hex(value)`

Create a colour from byte RGB values (`0`–`255`) or exactly six hexadecimal digits (optional leading `#`). Preset constructors include `default`, `teal`, `green`, `blue`, `purple`, `magenta`, `gold`, `orange`, `red`, `blurple`, and `dark_theme`. Instance methods include `r()`, `g()`, `b()`, `to_rgb()`, `to_hex()`, and `equals(other)`.

## Other exported helpers

`Asset`, `PartialEmoji`, `AllowedMentions`, and `Flags` are package exports.

- `AllowedMentions` exposes `all()`, `none()`, `to_dict()`, and `merge(other)`. Call `to_dict()` when building a raw payload; `Message` calls it automatically when passed an `AllowedMentions` instance.
- `Flags` (`lib/models/flags.lua`) provides `BaseFlags`, `SystemChannelFlags`, `MessageFlags`, `PublicUserFlags`, `ApplicationFlags`, `ChannelFlags`, `SKUFlags`, `MemberFlags`, and `RoleFlags`.

For uploads, use `File.new(path[, opts])` or `File.from_bytes(data, name[, opts])` from `discord.lua/lib/models/file` (`opts` accepts `filename`, `spoiler`, `description`, and `content_type`). Upload files provide `attachment(index)` for multipart message payloads; they are distinct from `discord.ui.File`, which serializes a Components v2 file display item.
