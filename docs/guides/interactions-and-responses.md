# Interactions and responses

Slash commands, context menus, buttons, selects, and modal submissions are Discord interactions. Their first response must be sent promptly; Discord invalidates an unacknowledged interaction after roughly three seconds.

## Slash-command response flow

```lua
bot:slash_command("slow", {
    description = "Perform deferred work",
    callback = function(ctx)
        ctx:defer()
        -- perform work without blocking the interaction acknowledgement
        ctx:edit("Finished")
    end,
})
```

`SlashCommandContext` provides:

| Method | Purpose |
|---|---|
| `respond(content, opts)` / `reply(content, opts)` | Initial channel-message response; `reply` is state-aware (responds initially, edits after defer or sends a followup when switching from ephemeral defer to `ephemeral = false`, and sends a followup once already responded). |
| `defer([opts])` | Deferred channel-message response (type 5). Accepts `ephemeral`, `flags`, and `with_response`. |
| `send_modal(modal)` | Opens a modal (type 9). |
| `edit(content, opts)` | Edit the original interaction response. |
| `original_response()` / `delete_original_response()` | Fetch or delete the original response. |
| `send_followup(content, opts)` | Create a follow-up and return a `Message`. |
| `fetch_followup`, `edit_followup`, `delete_followup` | Manage a follow-up by message ID. |

`opts` may contain `ephemeral`, `flags`, `tts`, `embeds`, `components`, `view`, `files`, `allowed_mentions`, `attachments`, `poll` (on `respond`), and `with_response` (on `respond` and `defer`) for methods that accept them. `ephemeral = true` sets flag `64`; passing a V2 `view` sets flag `32768` when `view:has_v2()` returns `true`.

## Component responses

A component callback receives `ComponentContext`. Use `update` to replace the message containing the component, `respond` (or state-aware `reply`) to send another message, `defer` to acknowledge work, `edit` to edit the response, `send_followup` for follow-ups, or `send_modal` to open a modal.

```lua
bot:interaction("refresh", function(ctx)
    ctx:update("Updated")
end)
```

`ComponentContext:defer({ with_message = true })` uses a deferred channel-message response (type 5) and accepts `ephemeral` and `flags`; without `with_message`, it uses a deferred message-update response (type 6).

## Error handling

Application-command callbacks are protected by `pcall`; failures emit `application_command_error` with `(ctx, err)`. Component, modal, and `Bot:interaction` callbacks run through `event_dispatch.run` inside `pcall`; failures emit `event_error` with `"component_interaction"`, `"modal_submit"`, or `"interaction"` as the first argument and the error as the second. Register error handlers and make sure every interaction path responds, updates, or defers.
