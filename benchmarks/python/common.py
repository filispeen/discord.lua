"""Shared timing, memory, and output helpers for discord.py benchmarks."""

from __future__ import annotations

import json
import os
import resource
import sys
import time
import urllib.request
from typing import Any

BENCH_MARKER = "BENCH_RESULT:"


def now_ns() -> int:
    return time.perf_counter_ns()


def ns_to_ms(ns: int) -> float:
    return ns / 1_000_000.0


def read_memory_mb() -> dict[str, float]:
    rss_kb = 0.0
    hwm_kb = 0.0
    try:
        with open("/proc/self/status", "r", encoding="utf-8") as handle:
            for line in handle:
                if line.startswith("VmRSS:"):
                    rss_kb = float(line.split()[1])
                elif line.startswith("VmHWM:"):
                    hwm_kb = float(line.split()[1])
    except OSError:
        ru = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss
        # macOS reports bytes; Linux reports KiB.
        hwm_kb = float(ru) / 1024.0 if sys.platform == "darwin" else float(ru)
        rss_kb = hwm_kb
    return {
        "rss_mb": round(rss_kb / 1024.0, 3),
        "peak_rss_mb": round(max(rss_kb, hwm_kb) / 1024.0, 3),
    }


def emit_result(payload: dict[str, Any]) -> None:
    print(BENCH_MARKER + json.dumps(payload, separators=(",", ":")), flush=True)


def http_post_json(url: str, body: dict[str, Any] | None = None, timeout: float = 15.0) -> dict[str, Any]:
    data = json.dumps(body or {}).encode("utf-8")
    req = urllib.request.Request(
        url,
        data=data,
        method="POST",
        headers={"Content-Type": "application/json", "Connection": "close"},
    )
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return json.loads(resp.read().decode("utf-8"))


def get_env_int(name: str, default: int) -> int:
    raw = os.environ.get(name, "").strip()
    return int(raw) if raw else default


def get_env_float(name: str, default: float) -> float:
    raw = os.environ.get(name, "").strip()
    return float(raw) if raw else default


def get_token() -> str:
    return os.environ.get("DISCORD_BOT_TOKEN") or os.environ.get("DISCORD_BOT_TOKEN_RAW") or ""


def sample_bot_user_payload() -> dict[str, Any]:
    return {
        "id": "100000000000000001",
        "username": "BenchBot",
        "discriminator": "0",
        "global_name": "BenchBot",
        "avatar": None,
        "bot": True,
        "system": False,
        "mfa_enabled": True,
        "verified": True,
        "flags": 0,
        "public_flags": 0,
    }


def sample_message_payload(content: str = "!ping arg1 arg2") -> dict[str, Any]:
    return {
        "id": "600000000000000001",
        "type": 0,
        "content": content,
        "channel_id": "300000000000000000",
        "guild_id": "200000000000000000",
        "author": {
            "id": "500000000000000001",
            "username": "bench_user",
            "discriminator": "0",
            "global_name": "Bench User",
            "avatar": None,
            "bot": False,
            "flags": 0,
            "public_flags": 0,
        },
        "member": {
            "nick": None,
            "avatar": None,
            "roles": [],
            "joined_at": "2026-01-01T00:00:00.000000+00:00",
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
        "timestamp": "2026-01-01T00:00:00.000000+00:00",
        "edited_timestamp": None,
        "flags": 0,
        "components": [],
    }


def sample_guild_payload() -> dict[str, Any]:
    return {
        "id": "200000000000000000",
        "name": "Benchmark Guild 0",
        "icon": None,
        "owner": False,
        "owner_id": "500000000000000001",
        "permissions": "104324673",
        "region": "us-east",
        "afk_channel_id": None,
        "afk_timeout": 300,
        "verification_level": 0,
        "default_message_notifications": 0,
        "explicit_content_filter": 0,
        "roles": [
            {
                "id": "200000000000000000",
                "name": "@everyone",
                "color": 0,
                "hoist": False,
                "position": 0,
                "permissions": "104324673",
                "managed": False,
                "mentionable": False,
                "flags": 0,
            }
        ],
        "emojis": [],
        "features": [],
        "mfa_level": 0,
        "application_id": None,
        "system_channel_id": "300000000000000000",
        "system_channel_flags": 0,
        "rules_channel_id": None,
        "max_members": 250000,
        "vanity_url_code": None,
        "description": None,
        "banner": None,
        "premium_tier": 0,
        "premium_subscription_count": 0,
        "preferred_locale": "en-US",
        "public_updates_channel_id": None,
        "nsfw_level": 0,
        "stickers": [],
        "premium_progress_bar_enabled": False,
        "joined_at": "2026-01-01T00:00:00.000000+00:00",
        "large": False,
        "unavailable": False,
        "member_count": 1,
        "voice_states": [],
        "members": [],
        "channels": [
            {
                "id": "300000000000000000",
                "type": 0,
                "guild_id": "200000000000000000",
                "position": 0,
                "permission_overwrites": [],
                "name": "bench-ch-0-0",
                "topic": None,
                "nsfw": False,
                "last_message_id": None,
                "rate_limit_per_user": 0,
                "parent_id": None,
                "flags": 0,
            }
        ],
        "threads": [],
        "presences": [],
        "stage_instances": [],
        "guild_scheduled_events": [],
    }
