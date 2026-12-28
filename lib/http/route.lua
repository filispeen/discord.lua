-- lib/http/route.lua
-- Centralized REST routes for the core Discord API surface. Wraps an
-- http.client instance so callers do not have to hand build endpoint
-- strings inline, matching pycord's discord/http.py one to one where it
-- fits.
--
-- Public Contract:
--   Route.new(http) -> Route
--     http: an http.client instance.
--
--   Every method below takes the http client's ids as plain arguments and
--   returns whatever http.client:request(...) returns (a decoded table, or
--   throws a typed error from core.errors on failure).

local class = require("../core/class")

local Route = class("Route")

function Route.new(http)
    local self = { http = http }
    setmetatable(self, { __index = Route })
    return self
end

local function opts_with_reason(reason)
    if reason then
        return { reason = reason }
    end
    return nil
end

local function encode_query_part(value)
    return (tostring(value):gsub("[^%w%-%._~,]", function(char)
        return string.format("%%%02X", string.byte(char))
    end))
end

local function query_string(params)
    if not params then
        return ""
    end
    local keys = {}
    for key, value in pairs(params) do
        if value ~= nil then
            keys[#keys + 1] = key
        end
    end
    if #keys == 0 then
        return ""
    end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    local parts = {}
    for _, key in ipairs(keys) do
        local value = params[key]
        if type(value) == "table" then
            value = table.concat(value, ",")
        end
        parts[#parts + 1] = encode_query_part(key) .. "=" .. encode_query_part(value)
    end
    return "?" .. table.concat(parts, "&")
end

local function encode_strict_query_part(value)
    return (tostring(value):gsub("[^%w%-%._~]", function(char)
        return string.format("%%%02X", string.byte(char))
    end))
end

local SEARCH_MESSAGE_PARAMS = {
    limit = true,
    offset = true,
    max_id = true,
    min_id = true,
    slop = true,
    content = true,
    mention_everyone = true,
    pinned = true,
    sort_by = true,
    sort_order = true,
    include_nsfw = true,
    channel_id = true,
    author_type = true,
    author_id = true,
    mentions = true,
    mentions_role_id = true,
    replied_to_user_id = true,
    replied_to_message_id = true,
    has = true,
    embed_type = true,
    embed_provider = true,
    link_hostname = true,
    attachment_filename = true,
    attachment_extension = true,
}

local function repeated_query_string(params, allowed_keys)
    if not params then
        return ""
    end
    local keys = {}
    for key, value in pairs(params) do
        if value ~= nil and (allowed_keys == nil or allowed_keys[key]) then
            keys[#keys + 1] = key
        end
    end
    if #keys == 0 then
        return ""
    end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    local parts = {}
    for _, key in ipairs(keys) do
        local value = params[key]
        local encoded_key = encode_strict_query_part(key)
        if type(value) == "table" then
            for _, item in ipairs(value) do
                if item ~= nil then
                    parts[#parts + 1] = encoded_key .. "=" .. encode_strict_query_part(item)
                end
            end
        else
            parts[#parts + 1] = encoded_key .. "=" .. encode_strict_query_part(value)
        end
    end
    if #parts == 0 then
        return ""
    end
    return "?" .. table.concat(parts, "&")
end

local function make_target_users_file_part(target_users_file)
    if type(target_users_file) == "table" then
        return {
            name = "target_users_file",
            filename = target_users_file.filename or "target_users.csv",
            content_type = target_users_file.content_type or "text/csv",
            data = target_users_file.data or "",
        }
    end
    return {
        name = "target_users_file",
        filename = "target_users.csv",
        content_type = "text/csv",
        data = tostring(target_users_file),
    }
end

-- Users

function Route:get_user(user_id)
    return self.http:get("/users/" .. user_id)
end

function Route:get_current_user()
    return self.http:get("/users/@me")
end

function Route:edit_current_user(payload)
    return self.http:patch("/users/@me", payload)
end

-- Channels

function Route:get_channel(channel_id)
    return self.http:get("/channels/" .. channel_id)
end

function Route:edit_channel(channel_id, payload, reason)
    return self.http:patch("/channels/" .. channel_id, payload, opts_with_reason(reason))
end

function Route:delete_channel(channel_id, reason)
    return self.http:delete("/channels/" .. channel_id, opts_with_reason(reason))
end

function Route:get_channel_messages(channel_id, params)
    return self.http:get("/channels/" .. channel_id .. "/messages" .. query_string(params))
end

function Route:edit_channel_permissions(channel_id, target_id, payload, reason)
    return self.http:put(
        "/channels/" .. channel_id .. "/permissions/" .. target_id,
        payload,
        opts_with_reason(reason)
    )
end

function Route:delete_channel_permission(channel_id, target_id, reason)
    return self.http:delete(
        "/channels/" .. channel_id .. "/permissions/" .. target_id,
        opts_with_reason(reason)
    )
end

-- Messages

function Route:send_message(channel_id, payload, files)
    if files and #files > 0 then
        local Multipart = require("./multipart")
        return self.http:post_multipart(
            "/channels/" .. channel_id .. "/messages",
            Multipart.with_attachments(payload, files),
            files
        )
    end
    return self.http:post("/channels/" .. channel_id .. "/messages", payload)
end

function Route:get_message(channel_id, message_id)
    return self.http:get("/channels/" .. channel_id .. "/messages/" .. message_id)
end

function Route:edit_message(channel_id, message_id, payload, files)
    if files and #files > 0 then
        local Multipart = require("./multipart")
        return self.http:patch_multipart(
            "/channels/" .. channel_id .. "/messages/" .. message_id,
            Multipart.with_attachments(payload, files),
            files
        )
    end
    return self.http:patch("/channels/" .. channel_id .. "/messages/" .. message_id, payload)
end

function Route:delete_message(channel_id, message_id, reason)
    return self.http:delete(
        "/channels/" .. channel_id .. "/messages/" .. message_id,
        opts_with_reason(reason)
    )
end

function Route:bulk_delete_messages(channel_id, message_ids, reason)
    return self.http:post(
        "/channels/" .. channel_id .. "/messages/bulk-delete",
        { messages = message_ids },
        opts_with_reason(reason)
    )
end

-- Guilds

function Route:get_guild(guild_id)
    return self.http:get("/guilds/" .. guild_id)
end

function Route:edit_guild(guild_id, payload, reason)
    return self.http:patch("/guilds/" .. guild_id, payload, opts_with_reason(reason))
end

function Route:get_guild_channels(guild_id)
    return self.http:get("/guilds/" .. guild_id .. "/channels")
end

function Route:create_guild_channel(guild_id, payload, reason)
    return self.http:post("/guilds/" .. guild_id .. "/channels", payload, opts_with_reason(reason))
end

function Route:search_guild_messages(guild_id, params)
    return self.http:get("/guilds/" .. guild_id .. "/messages/search" .. repeated_query_string(params, SEARCH_MESSAGE_PARAMS))
end

-- Members

function Route:get_member(guild_id, user_id)
    return self.http:get("/guilds/" .. guild_id .. "/members/" .. user_id)
end

function Route:get_members(guild_id, limit, after)
    local params = { limit = limit or 1 }
    if after then
        params.after = after
    end
    return self.http:get("/guilds/" .. guild_id .. "/members" .. query_string(params))
end

function Route:edit_member(guild_id, user_id, payload, reason)
    return self.http:patch(
        "/guilds/" .. guild_id .. "/members/" .. user_id,
        payload,
        opts_with_reason(reason)
    )
end

function Route:kick(guild_id, user_id, reason)
    return self.http:delete(
        "/guilds/" .. guild_id .. "/members/" .. user_id,
        opts_with_reason(reason)
    )
end

-- Bans

function Route:get_bans(guild_id, params)
    return self.http:get("/guilds/" .. guild_id .. "/bans" .. query_string(params))
end

function Route:get_ban(guild_id, user_id)
    return self.http:get("/guilds/" .. guild_id .. "/bans/" .. user_id)
end

function Route:ban(guild_id, user_id, delete_message_seconds, reason)
    local payload = {}
    if delete_message_seconds then
        payload.delete_message_seconds = delete_message_seconds
    end
    return self.http:put(
        "/guilds/" .. guild_id .. "/bans/" .. user_id,
        payload,
        opts_with_reason(reason)
    )
end

function Route:unban(guild_id, user_id, reason)
    return self.http:delete(
        "/guilds/" .. guild_id .. "/bans/" .. user_id,
        opts_with_reason(reason)
    )
end

-- Roles

function Route:get_roles(guild_id)
    return self.http:get("/guilds/" .. guild_id .. "/roles")
end

function Route:create_role(guild_id, payload, reason)
    return self.http:post("/guilds/" .. guild_id .. "/roles", payload, opts_with_reason(reason))
end

function Route:edit_role(guild_id, role_id, payload, reason)
    return self.http:patch(
        "/guilds/" .. guild_id .. "/roles/" .. role_id,
        payload,
        opts_with_reason(reason)
    )
end

function Route:delete_role(guild_id, role_id, reason)
    return self.http:delete(
        "/guilds/" .. guild_id .. "/roles/" .. role_id,
        opts_with_reason(reason)
    )
end

function Route:add_role(guild_id, user_id, role_id, reason)
    return self.http:put(
        "/guilds/" .. guild_id .. "/members/" .. user_id .. "/roles/" .. role_id,
        nil,
        opts_with_reason(reason)
    )
end

function Route:remove_role(guild_id, user_id, role_id, reason)
    return self.http:delete(
        "/guilds/" .. guild_id .. "/members/" .. user_id .. "/roles/" .. role_id,
        opts_with_reason(reason)
    )
end

function Route:pin_message(channel_id, message_id, reason)
    return self.http:put("/channels/" .. channel_id .. "/messages/pins/" .. message_id, nil, opts_with_reason(reason))
end

function Route:unpin_message(channel_id, message_id, reason)
    return self.http:delete("/channels/" .. channel_id .. "/messages/pins/" .. message_id, opts_with_reason(reason))
end

function Route:get_reaction_users(channel_id, message_id, emoji, params)
    return self.http:get(
        "/channels/" .. channel_id .. "/messages/" .. message_id .. "/reactions/" .. emoji .. query_string(params)
    )
end

function Route:get_active_threads(guild_id)
    return self.http:get("/guilds/" .. guild_id .. "/threads/active")
end

function Route:get_archived_threads(channel_id, kind, params)
    local query = query_string(params)
    local suffix = kind == "private" and "/private" or "/public"
    if kind == "joined_private" then
        suffix = "/users/@me/threads/archived/private"
        return self.http:get("/channels/" .. channel_id .. suffix .. query)
    end
    return self.http:get("/channels/" .. channel_id .. "/threads/archived" .. suffix .. query)
end

function Route:get_thread_member(channel_id, user_id, with_member)
    local suffix = with_member and "?with_member=true" or ""
    return self.http:get("/channels/" .. channel_id .. "/thread-members/" .. user_id .. suffix)
end

function Route:start_thread_from_message(channel_id, message_id, payload, reason)
    return self.http:post("/channels/" .. channel_id .. "/messages/" .. message_id .. "/threads", payload, opts_with_reason(reason))
end

function Route:start_thread(channel_id, payload, reason)
    return self.http:post("/channels/" .. channel_id .. "/threads", payload, opts_with_reason(reason))
end

function Route:start_forum_thread(channel_id, payload, files, reason)
    local endpoint = "/channels/" .. channel_id .. "/threads"
    if files and #files > 0 then
        local Multipart = require("./multipart")
        local copy = {}
        for key, value in pairs(payload or {}) do
            copy[key] = value
        end
        if type(copy.message) == "table" and copy.message.attachments == nil then
            copy.message = Multipart.with_attachments(copy.message, files)
        end
        return self.http:post_multipart(endpoint, copy, files, opts_with_reason(reason))
    end
    return self.http:post(endpoint, payload, opts_with_reason(reason))
end

function Route:create_webhook(channel_id, payload, reason)
    return self.http:post("/channels/" .. channel_id .. "/webhooks", payload, opts_with_reason(reason))
end

function Route:get_channel_webhooks(channel_id)
    return self.http:get("/channels/" .. channel_id .. "/webhooks")
end

function Route:follow_channel(channel_id, webhook_channel_id, reason)
    return self.http:post(
        "/channels/" .. channel_id .. "/followers",
        { webhook_channel_id = webhook_channel_id },
        opts_with_reason(reason)
    )
end

function Route:get_webhook(webhook_id)
    return self.http:get("/webhooks/" .. webhook_id)
end

function Route:get_webhook_with_token(webhook_id, webhook_token)
    return self.http:get("/webhooks/" .. webhook_id .. "/" .. webhook_token, { auth = false })
end

function Route:edit_webhook(webhook_id, payload, reason)
    return self.http:patch("/webhooks/" .. webhook_id, payload, opts_with_reason(reason))
end

function Route:delete_webhook(webhook_id, reason)
    return self.http:delete("/webhooks/" .. webhook_id, opts_with_reason(reason))
end

function Route:get_guild_emojis(guild_id)
    return self.http:get("/guilds/" .. guild_id .. "/emojis")
end

function Route:create_guild_emoji(guild_id, payload, reason)
    return self.http:post("/guilds/" .. guild_id .. "/emojis", payload, opts_with_reason(reason))
end

function Route:edit_guild_emoji(guild_id, emoji_id, payload, reason)
    return self.http:patch("/guilds/" .. guild_id .. "/emojis/" .. emoji_id, payload, opts_with_reason(reason))
end

function Route:delete_guild_emoji(guild_id, emoji_id, reason)
    return self.http:delete("/guilds/" .. guild_id .. "/emojis/" .. emoji_id, opts_with_reason(reason))
end

function Route:get_application_emojis(application_id)
    return self.http:get("/applications/" .. application_id .. "/emojis")
end

function Route:create_application_emoji(application_id, payload)
    return self.http:post("/applications/" .. application_id .. "/emojis", payload)
end

function Route:edit_application_emoji(application_id, emoji_id, payload)
    return self.http:patch("/applications/" .. application_id .. "/emojis/" .. emoji_id, payload)
end

function Route:delete_application_emoji(application_id, emoji_id)
    return self.http:delete("/applications/" .. application_id .. "/emojis/" .. emoji_id)
end

function Route:get_guild_stickers(guild_id)
    return self.http:get("/guilds/" .. guild_id .. "/stickers")
end

function Route:get_guild_sticker(guild_id, sticker_id)
    return self.http:get("/guilds/" .. guild_id .. "/stickers/" .. sticker_id)
end

-- Discord's Create Guild Sticker endpoint requires multipart/form-data with
-- individual name/description/tags fields and a "file" part (not payload_json).
function Route:create_guild_sticker(guild_id, payload, files, reason)
    local endpoint = "/guilds/" .. guild_id .. "/stickers"
    local file = files and files[1]
    if file then
        local file_part = {
            name = "file",
            filename = file.filename or "sticker.png",
            content_type = file.content_type or "image/png",
            data = file.data,
        }
        if self.http.request then
            local opts = opts_with_reason(reason) or {}
            opts.form_fields = {
                name = payload and payload.name,
                description = (payload and payload.description) or "",
                tags = payload and payload.tags,
            }
            opts.files = { file_part }
            return self.http:request("POST", endpoint, opts)
        end
        return self.http:post_multipart(endpoint, payload, { file_part }, opts_with_reason(reason))
    end
    return self.http:post(endpoint, payload, opts_with_reason(reason))
end

function Route:edit_guild_sticker(guild_id, sticker_id, payload, reason)
    return self.http:patch("/guilds/" .. guild_id .. "/stickers/" .. sticker_id, payload, opts_with_reason(reason))
end

function Route:delete_guild_sticker(guild_id, sticker_id, reason)
    return self.http:delete("/guilds/" .. guild_id .. "/stickers/" .. sticker_id, opts_with_reason(reason))
end

-- Interaction responses

function Route:create_interaction_response(interaction_id, interaction_token, payload, files, options)
    return self.http:post_interaction_callback(interaction_id, interaction_token, payload, files, options)
end

function Route:edit_interaction_response(application_id, interaction_token, payload, files)
    local endpoint = "/webhooks/" .. application_id .. "/" .. interaction_token .. "/messages/@original"
    if files and #files > 0 then
        local Multipart = require("./multipart")
        return self.http:patch_multipart(endpoint, Multipart.with_attachments(payload, files), files, { auth = false })
    end
    return self.http:patch(endpoint, payload, { auth = false })
end

function Route:get_original_interaction_response(application_id, interaction_token)
    return self.http:get("/webhooks/" .. application_id .. "/" .. interaction_token .. "/messages/@original", { auth = false })
end

function Route:delete_original_interaction_response(application_id, interaction_token)
    return self.http:delete("/webhooks/" .. application_id .. "/" .. interaction_token .. "/messages/@original", { auth = false })
end

function Route:create_followup_message(application_id, interaction_token, payload, files)
    local endpoint = "/webhooks/" .. application_id .. "/" .. interaction_token
    if files and #files > 0 then
        local Multipart = require("./multipart")
        return self.http:post_multipart(endpoint, Multipart.with_attachments(payload, files), files, { auth = false })
    end
    return self.http:post(endpoint, payload, { auth = false })
end

function Route:get_followup_message(application_id, interaction_token, message_id)
    return self.http:get("/webhooks/" .. application_id .. "/" .. interaction_token .. "/messages/" .. message_id, { auth = false })
end

function Route:edit_followup_message(application_id, interaction_token, message_id, payload, files)
    local endpoint = "/webhooks/" .. application_id .. "/" .. interaction_token .. "/messages/" .. message_id
    if files and #files > 0 then
        local Multipart = require("./multipart")
        return self.http:patch_multipart(endpoint, Multipart.with_attachments(payload, files), files, { auth = false })
    end
    return self.http:patch(endpoint, payload, { auth = false })
end

function Route:delete_followup_message(application_id, interaction_token, message_id)
    return self.http:delete("/webhooks/" .. application_id .. "/" .. interaction_token .. "/messages/" .. message_id, { auth = false })
end

-- Soundboard

function Route:get_default_sounds()
    return self.http:get("/soundboard-default-sounds")
end

function Route:get_guild_sounds(guild_id)
    return self.http:get("/guilds/" .. guild_id .. "/soundboard-sounds")
end

function Route:get_guild_sound(guild_id, sound_id)
    return self.http:get("/guilds/" .. guild_id .. "/soundboard-sounds/" .. sound_id)
end

function Route:create_guild_sound(guild_id, payload, reason)
    return self.http:post("/guilds/" .. guild_id .. "/soundboard-sounds", payload, opts_with_reason(reason))
end

function Route:edit_guild_sound(guild_id, sound_id, payload, reason)
    return self.http:patch(
        "/guilds/" .. guild_id .. "/soundboard-sounds/" .. sound_id,
        payload,
        opts_with_reason(reason)
    )
end

function Route:delete_guild_sound(guild_id, sound_id, reason)
    return self.http:delete(
        "/guilds/" .. guild_id .. "/soundboard-sounds/" .. sound_id,
        opts_with_reason(reason)
    )
end

function Route:send_soundboard_sound(channel_id, payload)
    return self.http:post("/channels/" .. channel_id .. "/send-soundboard-sound", payload)
end

-- Invites

-- When target_users_file is supplied, Discord requires multipart/form-data
-- with payload_json and a target_users_file CSV file part.
function Route:create_channel_invite(channel_id, payload, reason)
    local endpoint = "/channels/" .. channel_id .. "/invites"
    local target_users_file = payload and payload.target_users_file
    if target_users_file then
        local json_payload = {}
        for key, value in pairs(payload) do
            if key ~= "target_users_file" then
                json_payload[key] = value
            end
        end
        local file_part = make_target_users_file_part(target_users_file)
        if self.http.request then
            local opts = opts_with_reason(reason) or {}
            opts.body = json_payload
            opts.form_fields = {}
            opts.files = { file_part }
            return self.http:request("POST", endpoint, opts)
        end
        if self.http.post_multipart then
            return self.http:post_multipart(endpoint, json_payload, { file_part }, opts_with_reason(reason))
        end
    end
    return self.http:post(endpoint, payload, opts_with_reason(reason))
end

function Route:get_invite(invite_code, params)
    return self.http:get("/invites/" .. invite_code .. query_string(params))
end

function Route:delete_invite(invite_code, reason)
    return self.http:delete("/invites/" .. invite_code, opts_with_reason(reason))
end

function Route:get_invite_target_users(invite_code)
    return self.http:get("/invites/" .. invite_code .. "/target-users")
end

function Route:get_invite_target_users_job_status(invite_code)
    return self.http:get("/invites/" .. invite_code .. "/target-users/job-status")
end

function Route:edit_invite_target_users(invite_code, payload)
    local endpoint = "/invites/" .. invite_code .. "/target-users"
    local target_users_file = type(payload) == "table" and payload.target_users_file or payload
    local file_part = make_target_users_file_part(target_users_file)
    if self.http.request then
        return self.http:request("PUT", endpoint, {
            form_fields = {},
            files = { file_part },
        })
    end
    if self.http.put_multipart then
        return self.http:put_multipart(endpoint, nil, { file_part })
    end
    return self.http:put(endpoint, { target_users_file = target_users_file })
end

-- Scheduled events

function Route:get_guild_scheduled_events(guild_id, with_user_count)
    local query = query_string({ with_user_count = with_user_count and "true" or "false" })
    return self.http:get("/guilds/" .. guild_id .. "/scheduled-events" .. query)
end

function Route:get_guild_scheduled_event(guild_id, event_id, with_user_count)
    local query = query_string({ with_user_count = with_user_count and "true" or "false" })
    return self.http:get("/guilds/" .. guild_id .. "/scheduled-events/" .. event_id .. query)
end

function Route:create_guild_scheduled_event(guild_id, payload, reason)
    return self.http:post("/guilds/" .. guild_id .. "/scheduled-events", payload, opts_with_reason(reason))
end

-- AutoMod

function Route:get_auto_moderation_rules(guild_id)
    return self.http:get("/guilds/" .. guild_id .. "/auto-moderation/rules")
end

function Route:get_auto_moderation_rule(guild_id, rule_id)
    return self.http:get("/guilds/" .. guild_id .. "/auto-moderation/rules/" .. rule_id)
end

function Route:create_auto_moderation_rule(guild_id, payload, reason)
    return self.http:post("/guilds/" .. guild_id .. "/auto-moderation/rules", payload, opts_with_reason(reason))
end

-- Audit Log

function Route:get_audit_logs(guild_id, params)
    return self.http:get("/guilds/" .. guild_id .. "/audit-logs" .. query_string(params))
end

-- Welcome Screen

function Route:get_welcome_screen(guild_id)
    return self.http:get("/guilds/" .. guild_id .. "/welcome-screen")
end

function Route:edit_welcome_screen(guild_id, payload, reason)
    return self.http:patch("/guilds/" .. guild_id .. "/welcome-screen", payload, opts_with_reason(reason))
end

-- Widget

function Route:get_widget(guild_id)
    return self.http:get("/guilds/" .. guild_id .. "/widget.json")
end

function Route:edit_widget(guild_id, payload, reason)
    return self.http:patch("/guilds/" .. guild_id .. "/widget", payload, opts_with_reason(reason))
end

-- Stage Instances

function Route:get_stage_instance(channel_id)
    return self.http:get("/stage-instances/" .. channel_id)
end

function Route:create_stage_instance(payload, reason)
    return self.http:post("/stage-instances", payload, opts_with_reason(reason))
end

function Route:edit_stage_instance(channel_id, payload, reason)
    return self.http:patch("/stage-instances/" .. channel_id, payload, opts_with_reason(reason))
end

function Route:delete_stage_instance(channel_id, reason)
    return self.http:delete("/stage-instances/" .. channel_id, opts_with_reason(reason))
end

-- Integrations

function Route:get_all_integrations(guild_id)
    return self.http:get("/guilds/" .. guild_id .. "/integrations")
end

function Route:edit_integration(guild_id, integration_id, payload)
    return self.http:patch("/guilds/" .. guild_id .. "/integrations/" .. integration_id, payload)
end

function Route:sync_integration(guild_id, integration_id)
    return self.http:post("/guilds/" .. guild_id .. "/integrations/" .. integration_id .. "/sync", {})
end

function Route:delete_integration(guild_id, integration_id, reason)
    return self.http:delete(
        "/guilds/" .. guild_id .. "/integrations/" .. integration_id,
        opts_with_reason(reason)
    )
end

-- Templates

function Route:get_template(code)
    return self.http:get("/guilds/templates/" .. code)
end

function Route:get_guild_templates(guild_id)
    return self.http:get("/guilds/" .. guild_id .. "/templates")
end

function Route:create_template(guild_id, payload)
    return self.http:post("/guilds/" .. guild_id .. "/templates", payload)
end

function Route:sync_template(guild_id, code)
    return self.http:put("/guilds/" .. guild_id .. "/templates/" .. code, {})
end

function Route:edit_template(guild_id, code, payload)
    return self.http:patch("/guilds/" .. guild_id .. "/templates/" .. code, payload)
end

function Route:delete_template(guild_id, code)
    return self.http:delete("/guilds/" .. guild_id .. "/templates/" .. code)
end

function Route:get_current_application()
    return self.http:get("/applications/@me")
end

function Route:edit_current_application(payload)
    return self.http:patch("/applications/@me", payload)
end

function Route:get_application(application_id)
    return self.http:get("/applications/" .. application_id .. "/rpc")
end

function Route:get_application_role_connection_metadata(application_id)
    return self.http:get("/applications/" .. application_id .. "/role-connections/metadata")
end

function Route:update_application_role_connection_metadata(application_id, payload)
    return self.http:put("/applications/" .. application_id .. "/role-connections/metadata", payload)
end

function Route:get_skus(application_id)
    return self.http:get("/applications/" .. application_id .. "/skus")
end

function Route:get_entitlements(application_id, params)
    return self.http:get("/applications/" .. application_id .. "/entitlements" .. query_string(params))
end

local function validate_entitlement_path_id(value, label)
    if type(value) == "number" then
        if value ~= value or value == math.huge or value == -math.huge or math.floor(value) ~= value then
            error(label .. " must be a valid finite integer or non-empty string", 0)
        end
    elseif type(value) ~= "string" then
        error(label .. " is required for get_entitlement", 0)
    end
    local str = tostring(value)
    if str == "" or str:find("[/?#%s%c%%\\]") then
        error(label .. " must be a valid non-empty ID", 0)
    end
    return str
end

function Route:get_entitlement(application_id, entitlement_id)
    local app_id = validate_entitlement_path_id(application_id, "application_id")
    local eid = validate_entitlement_path_id(entitlement_id, "entitlement_id")
    return self.http:get("/applications/" .. app_id .. "/entitlements/" .. eid)
end

function Route:consume_entitlement(application_id, entitlement_id)
    return self.http:post("/applications/" .. application_id .. "/entitlements/" .. entitlement_id .. "/consume")
end

function Route:create_test_entitlement(application_id, payload)
    return self.http:post("/applications/" .. application_id .. "/entitlements", payload)
end

function Route:delete_test_entitlement(application_id, entitlement_id)
    return self.http:delete("/applications/" .. application_id .. "/entitlements/" .. entitlement_id)
end

function Route:get_sku_subscriptions(sku_id, params)
    return self.http:get("/skus/" .. sku_id .. "/subscriptions" .. query_string(params))
end

function Route:get_subscription(sku_id, subscription_id)
    return self.http:get("/skus/" .. sku_id .. "/subscriptions/" .. subscription_id)
end

function Route:get_onboarding(guild_id)
    return self.http:get("/guilds/" .. guild_id .. "/onboarding")
end

function Route:edit_onboarding(guild_id, payload, reason)
    return self.http:put("/guilds/" .. guild_id .. "/onboarding", payload, opts_with_reason(reason))
end

function Route:modify_guild_incident_actions(guild_id, payload, reason)
    return self.http:put("/guilds/" .. guild_id .. "/incident-actions", payload, opts_with_reason(reason))
end

return Route
