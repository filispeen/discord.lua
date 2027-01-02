# Interaction contexts

## `SlashCommandContext`

Application-command callbacks receive a context that copies interaction fields and provides parsed arguments.

### `ctx:get_arg(name[, default])`

Returns the parsed argument value if it is not `nil` (so `false`, `0`, and `""` are preserved); otherwise returns `default`.

### `ctx:require_arg(name)`

Returns the parsed argument value or raises `Missing required argument: <name>`.

### `ctx:has_permissions(perm)`

Checks `self.member_permissions` against `perm`.

### `ctx.target_user` / `ctx.target_message`

Set for user and message context menu commands when `interaction.data.target_id` is present in `interaction.data.resolved`.

### `ctx.entitlements`

Array of typed `Entitlement` models parsed from `interaction.entitlements` (with the underlying HTTP client attached so `entitlement:consume()` and `entitlement:delete()` work directly), or an empty table `{}` when none are present. Available on `SlashCommandContext`, `ComponentContext`, and `AutocompleteContext`.

### Responses

`respond`, `reply`, `defer`, `send_modal`, `edit`, `original_response`, `delete_original_response`, `send_followup`, `fetch_followup`, `edit_followup`, and `delete_followup` are described in [Interactions and responses](../guides/interactions-and-responses.md).

## `ComponentContext`

Component and modal-submit callbacks receive a context that copies the raw interaction and exposes:

| Field | Description |
|---|---|
| `author` / `member` / `member_permissions` / `guild` | Normalized interaction author, raw member table, permission bitfield, and `{ id = interaction.guild_id }` when `guild_id` is present. |
| `custom_id` | `interaction.data.custom_id`. |
| `component_type` | `interaction.data.component_type`. |
| `values` | `interaction.data.values`, when supplied. |
| `resolved` | `interaction.data.resolved`, when supplied. |
| `values_by_id` | Map of submitted modal/component values by `custom_id` (ignores `json.null` while preserving numeric `0`). |
| `attachments_by_id` | Map of resolved attachment objects by `custom_id` for `FileUpload` (type 19) modal submissions (also accessible via `ctx:get_attachments(custom_id)`). |
| `entitlements` | Array of typed `Entitlement` models parsed from `interaction.entitlements`. |
| `interaction_id` / `interaction_token` | Values used to create the interaction response. |
| `matches` / `match` | Wildcard capture list and first capture when routed via a wildcard `Bot:interaction` or `Bot:add_modal` pattern. |

### `ctx:respond(content[, opts])`

Sends an interaction channel message (response type 4).

### `ctx:update(content[, opts])`

Updates the source message (response type 7).

### `ctx:defer([opts])`

Defers the message update (type 6), or a channel-message response (type 5) when `opts.with_message` is true. `opts.ephemeral` and `opts.flags` are applied when `opts.with_message` is true.

### `ctx:reply(content[, opts])` / `ctx:edit(content[, opts])` / `ctx:send_followup(content[, opts])` / `ctx:send_modal(modal)`

`reply` is state-aware across initial, deferred, and deferred-update states. `edit` edits the original interaction response, `send_followup` posts a follow-up message, and `send_modal` opens a modal (type 9). `ctx:has_permissions(perm)` checks `self.member_permissions`.

All REST-backed response methods raise when the context has no REST client attached.

## `AutocompleteContext`

Autocomplete callbacks receive `value`, `options`, `command`, `entitlements` (array of typed `Entitlement` models), `interaction`, `bot`, and `client`. Call `ctx:respond(choices)` to send type-8 autocomplete choices; if the callback returns a table without calling `ctx:respond`, the dispatcher sends it automatically when a REST client is available.

## `BridgeContext`

Bridge callbacks receive `author`, `guild`, `channel`, `bot`, `args`, `is_app`, and `followup`. It normalizes `respond`, `reply` (alias for `respond`), and `defer([opts])` (accepting `ephemeral` and `flags` on the app path) across prefix and slash commands. See [Hybrid commands](../guides/hybrid-commands.md) for the differing behavior.
