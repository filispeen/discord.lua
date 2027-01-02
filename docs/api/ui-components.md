# UI components

All UI components listed below are exported on `discord.ui` and available individually under `discord.lua/lib/ui/...`. Only the base `Item` class (`discord.lua/lib/ui/item`) is not re-exported from `require("discord.lua")`. Every UI item class except `View` and `Modal` inherits from `Item` (`class.isInstanceOf(x, Item)`).

## `View`

### `View.new([opts])`

Creates a view. `opts.timeout` is a timeout in milliseconds.

### `view:add(item)` / `view:remove(item_or_custom_id)` / `view:clear()`

Manage view items and return the view. For items without `v2 = true` and `type ~= "action_row"`, `view:add(item)` validates `item.row` as an integer in `0..4` (rejecting floats and `NaN`), matching `item:set_row(row)`. Direct mutation of `item.row` to another integer in `0..4` moves the item on the next `to_components()` call; `to_components()` does not re-validate mutated values and ignores rows outside `0..4`.

### `view:find_item(custom_id)`

Recursively searches view items (across `ActionRow`, `Section.accessory`, `Label.component`, `Container`, `Collapsible`, and `OverflowMenu` groups) and returns the matching item or `nil`.

### `view:has_v2()`

Recursively checks whether any item has `v2 == true` or `is_v2_component == true` (across `accessory`, `component`, `items`, `components`, and `groups`). Use this to decide when to set `IS_COMPONENTS_V2` (`32768`) on outgoing message flags.

### `view:timeout(milliseconds)` / `view:start_timeout()` / `view:stop()`

Sets the timeout, starts (or restarts) the timeout timer, or stops the view. `Bot:component(view)` calls `view:start_timeout()` automatically. Stopped views are skipped by the Bot dispatcher.

### `view:to_components()`

Returns an array suitable for an interaction response's `components` option. Items without `v2 = true` or `type == "action_row"` (including `Button`, `Select`, and `OverflowMenu`, which sets `is_v2_component = true` rather than `v2 = true`) are grouped into `ActionRow` containers by `item.row`.

## Standard items

| Module | Constructor | Payload method |
|---|---|---|
| `ui/item` | `Item.new(kind)` | `set_row(row)`, `to_component()` (base class) |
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
