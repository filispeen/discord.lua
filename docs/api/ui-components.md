# UI components

UI modules are currently loaded from `discord.lua/lib/ui/...`; they are not all re-exported from `require("discord.lua")`.

## `View`

### `View.new([opts])`

Creates a view. `opts.timeout` is a timeout in milliseconds.

### `view:add(item)` / `view:remove(item_or_custom_id)` / `view:clear()`

Manage view items and return the view.

### `view:find_item(custom_id)`

Recursively searches view items (including `ActionRow`, `Section.accessory`, `Container`, `Collapsible`, and `OverflowMenu` groups) and returns the matching item or `nil`.

### `view:has_v2()`

Recursively checks whether the view contains any Components V2 item (including `Collapsible`, `Container`, `Section`, or `OverflowMenu` inside an `ActionRow` or `Section.accessory`). Use this to decide when to set `IS_COMPONENTS_V2` (`32768`) on outgoing message flags.

### `view:timeout(milliseconds)` / `view:stop()`

Sets the timeout or stops the view. Stopped views are not searched by the Bot dispatcher.

### `view:to_components()`

Returns an array suitable for an interaction response's `components` option. Non-top-level items such as `Button`, `Select`, and `OverflowMenu` are automatically grouped into `ActionRow` containers.

## Standard items

| Module | Constructor | Payload method |
|---|---|---|
| `ui/button` | `Button.new(opts)` | `to_component()` |
| `ui/select` | `Select.new(opts)` | `add_option`, `to_component()` |
| `ui/input_text` | `InputText.new(opts)` | `refresh_state`, `to_component()` |
| `ui/modal` | `Modal.new(opts)` | `add_item`, `to_component`, `stop` |
| `ui/action_row` | `ActionRow.new(opts)` | `add_item`, `remove`, `get_item`, `to_component` |

`Button`, `MenuActionItem`, and other interactive items may have `custom_id` and `callback` in their options. The dispatcher invokes the item's callback when it finds a matching active view item.

## Components v2 and form helpers

The repository also implements `Container`, `Section`, `TextDisplay`, `MediaGallery`, `Separator`, `Thumbnail`, `Label`, `FileUpload`, `ColorPicker`, `Checkbox`, `CheckboxGroup`, `RadioGroup`, `Collapsible`, `OverflowMenu`, and `MenuActionItem` (all exported on `discord.ui`).

- **`FileUpload` (type 19):** accepts `file_types` (non-empty array of 1 to 10 strings: `"image"`, `"video"`, `"audio"`, or dot-prefixed extensions such as `".pdf"` without whitespace, control characters, `..`, `/`, or `\`) and `refresh_state(data)` (normalizes `json.null` to `nil`).
- **`ColorPicker` (type 28):** modal input wrapped in `Label`, supporting `custom_id`, `required`, `default` (RGB integer `0x000000`..`0xFFFFFF`), `id`, and `refresh_state(data)` (normalizes `json.null` to `nil` while preserving `0`).
- **`Thumbnail` (type 11):** supports `size` (`enums.THUMBNAIL_SIZE`: `LARGE_RESPONSIVE = 0`, `LARGE = 1`, `MEDIUM_RESPONSIVE = 2`, `MEDIUM = 3`, `SMALL = 4`) and optional `id`.
- **`Collapsible` (type 24):** V2 layout container with 1 to 10 items (`label`, optional `description`, `expanded`, and 1+ child components: `ActionRow`, `Section`, `TextDisplay`, `MediaGallery`, `File`, `Separator`). Allowed top-level or inside `Container`; nesting `Collapsible` or `Container` inside `Collapsible` is rejected.
- **`OverflowMenu` (type 25) and `MenuActionItem` (type 26):** `OverflowMenu` holds 1 to 8 groups with at most 8 `MenuActionItem` items in total across all groups. Place `OverflowMenu` inside an `ActionRow` (width 1, alongside `Button`, never with `Select`) or as `Section.accessory`; adding it directly to a `View` wraps it in an `ActionRow`. `MenuActionItem` supports `style` (`enums.MENU_ACTION_ITEM_STYLE`: `DEFAULT = 1`, `DANGER = 2`, `LINK = 3`, or `"default"`, `"danger"`, `"link"`), `label`, `custom_id` or `url`, `description`, `emoji`, `disabled`, `id`, and `callback`.

Use this API for messages and modal payload construction only after checking Discord component compatibility. Library-side constructors serialize values but do not replace Discord's server validation.
