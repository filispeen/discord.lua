# Interaction contexts

## `SlashCommandContext`

Application-command callbacks receive a context that copies interaction fields and provides parsed arguments.

### `ctx:get_arg(name[, default])`

Returns the parsed argument value if truthy; otherwise returns `default`.

### `ctx:require_arg(name)`

Returns the parsed argument value or raises `Missing required argument: <name>`.

### `ctx.entitlements`

Array of typed `Entitlement` models parsed from `interaction.entitlements` (with the underlying HTTP client attached so `entitlement:consume()` and `entitlement:delete()` work directly), or an empty table `{}` when none are present. Available on `SlashCommandContext`, `ComponentContext`, and `AutocompleteContext`.

### Responses

`respond`, `reply`, `defer`, `edit`, `original_response`, `delete_original_response`, `send_followup`, `fetch_followup`, `edit_followup`, and `delete_followup` are described in [Interactions and responses](../guides/interactions-and-responses.md).

## `ComponentContext`

Component callbacks receive a context that copies the raw interaction and exposes:

| Field | Description |
|---|---|
| `custom_id` | `interaction.data.custom_id`. |
| `component_type` | `interaction.data.component_type`. |
| `values` | `interaction.data.values`, when supplied. |
| `values_by_id` | Map of submitted modal/component values by `custom_id` (ignores `json.null` while preserving numeric `0`). |
| `attachments_by_id` | Map of resolved attachment objects by `custom_id` for `FileUpload` (type 19) modal submissions (also accessible via `ctx:get_attachments(custom_id)`). |
| `entitlements` | Array of typed `Entitlement` models parsed from `interaction.entitlements`. |
| `interaction_id` / `interaction_token` | Values used to create the interaction response. |

### `ctx:respond(content[, opts])`

Sends an interaction channel message (response type 4).

### `ctx:update(content[, opts])`

Updates the source message (response type 7).

### `ctx:defer([opts])`

Defers the message update (type 6), or a channel-message response (type 5) when `opts.with_message` is true.

All three raise when the client has no REST interface.

## `AutocompleteContext`

Autocomplete callbacks receive `value`, `options`, `command`, `entitlements` (array of typed `Entitlement` models), `interaction`, `bot`, and `client`.

## `BridgeContext`

Bridge callbacks receive `author`, `guild`, `channel`, `bot`, `args`, `is_app`, and `followup`. It normalizes response methods across prefix and slash commands. See [Hybrid commands](../guides/hybrid-commands.md) for the differing behavior.
