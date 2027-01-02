"""Deterministic Discord API v10 fixtures shared by all benchmark targets."""

from __future__ import annotations

from typing import Any

BOT_ID = "100000000000000001"
DEFAULT_TIMESTAMP = "2026-01-01T00:00:00.000000+00:00"
DEFAULT_PERMISSIONS = "104324673"
DEFAULT_ROLE_PERMISSIONS = "104324673"
RATE_LIMIT_CHANNEL_ID = "429000"


def guild_id_for(guild_idx: int) -> str:
    return str(200_000_000_000_000_000 + guild_idx)


def channel_id_for(guild_idx: int, channel_idx: int) -> str:
    return str(300_000_000_000_000_000 + guild_idx * 10_000 + channel_idx)


def role_id_for(guild_idx: int, role_idx: int) -> str:
    if role_idx == 0:
        return guild_id_for(guild_idx)
    return str(400_000_000_000_000_000 + guild_idx * 10_000 + role_idx)


def user_id_for(guild_idx: int, member_idx: int) -> str:
    return str(500_000_000_000_000_000 + guild_idx * 100_000 + member_idx)


def message_id_for(seq: int) -> str:
    return str(600_000_000_000_000_000 + seq)


def make_user(
    user_id: str,
    username: str,
    *,
    bot: bool = False,
    global_name: str | None = None,
) -> dict[str, Any]:
    return {
        "id": user_id,
        "username": username,
        "discriminator": "0",
        "global_name": global_name if global_name is not None else username,
        "avatar": None,
        "bot": bot,
        "system": False,
        "mfa_enabled": True,
        "banner": None,
        "accent_color": None,
        "locale": "en-US",
        "verified": True,
        "flags": 0,
        "public_flags": 0,
    }


def make_bot_user() -> dict[str, Any]:
    return make_user(BOT_ID, "BenchBot", bot=True, global_name="BenchBot")


def make_application() -> dict[str, Any]:
    return {
        "id": BOT_ID,
        "name": "BenchBot",
        "icon": None,
        "description": "Discord library benchmark bot",
        "bot_public": True,
        "bot_require_code_grant": False,
        "verify_key": "0" * 64,
        "flags": 0,
        "owner": make_user("100000000000000000", "BenchOwner", bot=False),
        "team": None,
        "guild_id": None,
        "rpc_origins": [],
        "tags": [],
        "terms_of_service_url": None,
        "privacy_policy_url": None,
    }


def make_gateway_bot_payload(ws_url: str) -> dict[str, Any]:
    return {
        "url": ws_url,
        "shards": 1,
        "session_start_limit": {
            "total": 1000,
            "remaining": 1000,
            "reset_after": 14_400_000,
            "max_concurrency": 1,
        },
    }


def make_ready_payload(ws_url: str, guild_ids: list[str]) -> dict[str, Any]:
    return {
        "v": 10,
        "user": make_bot_user(),
        "guilds": [{"id": gid, "unavailable": True} for gid in guild_ids],
        # Empty arrays required by Discordia's v8 EventHandler.READY (ignored by v10 targets)
        "private_channels": [],
        "relationships": [],
        "presences": [],
        "session_id": "bench-session-0001",
        "resume_gateway_url": ws_url,
        "shard": [0, 1],
        "application": {"id": BOT_ID, "flags": 0},
    }


def make_guild_create(
    guild_idx: int,
    channels_per_guild: int,
    roles_per_guild: int,
    members_per_guild: int,
) -> dict[str, Any]:
    gid = guild_id_for(guild_idx)
    first_channel_id = channel_id_for(guild_idx, 0) if channels_per_guild > 0 else None

    roles: list[dict[str, Any]] = []
    for r_idx in range(max(1, roles_per_guild)):
        is_everyone = r_idx == 0
        roles.append(
            {
                "id": role_id_for(guild_idx, r_idx),
                "name": "@everyone" if is_everyone else f"role-{guild_idx}-{r_idx}",
                "color": 0 if is_everyone else (0x100000 + r_idx * 4096) & 0xFFFFFF,
                "hoist": False,
                "icon": None,
                "unicode_emoji": None,
                "position": r_idx,
                "permissions": DEFAULT_ROLE_PERMISSIONS,
                "managed": False,
                "mentionable": False,
                "flags": 0,
            }
        )

    channels: list[dict[str, Any]] = []
    for c_idx in range(channels_per_guild):
        channels.append(
            {
                "id": channel_id_for(guild_idx, c_idx),
                "type": 0,
                "guild_id": gid,
                "position": c_idx,
                "permission_overwrites": [],
                "name": f"bench-ch-{guild_idx}-{c_idx}",
                "topic": f"Benchmark channel {c_idx} in guild {guild_idx}",
                "nsfw": False,
                "last_message_id": None,
                "rate_limit_per_user": 0,
                "parent_id": None,
                "flags": 0,
            }
        )

    members: list[dict[str, Any]] = []
    for m_idx in range(members_per_guild):
        uid = user_id_for(guild_idx, m_idx)
        member_roles = [role_id_for(guild_idx, 1)] if len(roles) > 1 and m_idx % 3 == 0 else []
        members.append(
            {
                "user": make_user(uid, f"user_{guild_idx}_{m_idx}", bot=False),
                "nick": None,
                "avatar": None,
                "roles": member_roles,
                "joined_at": DEFAULT_TIMESTAMP,
                "premium_since": None,
                "deaf": False,
                "mute": False,
                "flags": 0,
                "pending": False,
            }
        )

    # Always ensure the bot itself is present as a member so discord.py / discord.js
    # guild.me lookups behave identically to production guilds.
    members.append(
        {
            "user": make_bot_user(),
            "nick": None,
            "avatar": None,
            "roles": [],
            "joined_at": DEFAULT_TIMESTAMP,
            "premium_since": None,
            "deaf": False,
            "mute": False,
            "flags": 0,
            "pending": False,
        }
    )

    owner_id = user_id_for(guild_idx, 0) if members_per_guild > 0 else BOT_ID

    return {
        "id": gid,
        "name": f"Benchmark Guild {guild_idx}",
        "icon": None,
        "icon_hash": None,
        "splash": None,
        "discovery_splash": None,
        "owner": False,
        "owner_id": owner_id,
        "permissions": DEFAULT_PERMISSIONS,
        "region": "us-east",
        "afk_channel_id": None,
        "afk_timeout": 300,
        "widget_enabled": False,
        "widget_channel_id": None,
        "verification_level": 0,
        "default_message_notifications": 0,
        "explicit_content_filter": 0,
        "roles": roles,
        "emojis": [],
        "features": [],
        "mfa_level": 0,
        "application_id": None,
        "system_channel_id": first_channel_id,
        "system_channel_flags": 0,
        "rules_channel_id": None,
        "max_presences": None,
        "max_members": 250_000,
        "vanity_url_code": None,
        "description": None,
        "banner": None,
        "premium_tier": 0,
        "premium_subscription_count": 0,
        "preferred_locale": "en-US",
        "public_updates_channel_id": None,
        "max_video_channel_users": 25,
        "nsfw_level": 0,
        "stickers": [],
        "premium_progress_bar_enabled": False,
        "safety_alerts_channel_id": None,
        "incidents_data": None,
        "joined_at": DEFAULT_TIMESTAMP,
        "large": False,
        "unavailable": False,
        "member_count": len(members),
        "voice_states": [],
        "members": members,
        "channels": channels,
        "threads": [],
        "presences": [],
        "stage_instances": [],
        "guild_scheduled_events": [],
    }


def make_message_create(
    seq: int,
    guild_id: str,
    channel_id: str,
    author_id: str,
    content: str | None = None,
) -> dict[str, Any]:
    msg_content = (
        content
        if content is not None
        else f"Benchmark message #{seq}: payload testing throughput and cache behavior."
    )
    author = make_user(author_id, f"user_{author_id[-4:]}", bot=False)
    return {
        "id": message_id_for(seq),
        "type": 0,
        "content": msg_content,
        "channel_id": channel_id,
        "guild_id": guild_id,
        "author": author,
        "member": {
            "nick": None,
            "avatar": None,
            "roles": [],
            "joined_at": DEFAULT_TIMESTAMP,
            "deaf": False,
            "mute": False,
            "flags": 0,
            "pending": False,
        },
        "attachments": [],
        "embeds": [],
        "mentions": [],
        "mention_roles": [],
        "pinned": False,
        "mention_everyone": False,
        "tts": False,
        "timestamp": DEFAULT_TIMESTAMP,
        "edited_timestamp": None,
        "flags": 0,
        "components": [],
    }


def make_rest_message_response(channel_id: str, seq: int, content: str = "bench") -> dict[str, Any]:
    return {
        "id": message_id_for(seq),
        "type": 0,
        "content": content,
        "channel_id": channel_id,
        "author": make_bot_user(),
        "attachments": [],
        "embeds": [],
        "mentions": [],
        "mention_roles": [],
        "pinned": False,
        "mention_everyone": False,
        "tts": False,
        "timestamp": DEFAULT_TIMESTAMP,
        "edited_timestamp": None,
        "flags": 0,
        "components": [],
    }
