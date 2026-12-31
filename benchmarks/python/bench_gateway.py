"""Local mock Gateway hydration, caching, and MESSAGE_CREATE burst benchmark for discord.py."""

from __future__ import annotations

import asyncio
import gc
import json
import logging
import os
import platform
import sys
import urllib.parse
import urllib.request

import discord
import discord.gateway
import discord.http
import yarl
from discord.ext import commands

from common import (
    emit_result,
    get_env_int,
    http_post_json,
    now_ns,
    ns_to_ms,
    read_memory_mb,
)


def _fetch_ws_url(http_base: str) -> str:
    with urllib.request.urlopen(f"{http_base}/gateway", timeout=10.0) as resp:
        data = json.loads(resp.read().decode("utf-8"))
    return str(data["url"])


async def run() -> None:
    logging.basicConfig(level=logging.WARNING, stream=sys.stderr)

    http_base = os.environ.get("BENCH_HTTP_BASE", "").rstrip("/")
    if not http_base:
        raise RuntimeError("BENCH_HTTP_BASE environment variable is required")

    parsed = urllib.parse.urlsplit(http_base)
    http_origin = f"{parsed.scheme}://{parsed.netloc}"

    expected_guilds = get_env_int("BENCH_GUILDS", 5)
    expected_messages = get_env_int("BENCH_MESSAGES", 5000)
    cache_mode = os.environ.get("BENCH_CACHE_MODE", "aligned").strip().lower()
    message_cache_limit = get_env_int("BENCH_MESSAGE_CACHE", 1000)

    ws_url = await asyncio.to_thread(_fetch_ws_url, http_base)
    ws_yarl = yarl.URL(ws_url)
    discord.http.Route.BASE = http_base
    discord.gateway.DiscordWebSocket.DEFAULT_GATEWAY = ws_yarl

    intents = discord.Intents(
        guilds=True,
        members=True,
        guild_messages=True,
        message_content=True,
    )
    bot_kwargs: dict[str, object] = {
        "command_prefix": "!",
        "intents": intents,
        "help_command": None,
        "chunk_guilds_at_startup": False,
    }
    if cache_mode == "aligned":
        bot_kwargs["max_messages"] = message_cache_limit

    bot = commands.Bot(**bot_kwargs)  # type: ignore[arg-type]
    if hasattr(bot, "_gateway"):
        bot._gateway = ws_yarl

    ready_done = asyncio.Event()
    burst_done = asyncio.Event()
    guild_count = 0
    msg_count = 0
    t_start = 0
    t_guild_done = 0
    t_burst_start = 0
    t_burst_end = 0
    lookup_ops_per_sec = 0.0
    cache_rss_mb = 0.0

    @bot.event
    async def on_ready() -> None:
        nonlocal guild_count, t_guild_done
        guild_count = len(bot.guilds)
        if not ready_done.is_set():
            t_guild_done = now_ns()
            ready_done.set()

    @bot.event
    async def on_message(_message: discord.Message) -> None:
        nonlocal msg_count, t_burst_end
        if not ready_done.is_set():
            return
        msg_count += 1
        if msg_count >= expected_messages and not burst_done.is_set():
            t_burst_end = now_ns()
            burst_done.set()

    async def driver() -> None:
        nonlocal t_burst_start, lookup_ops_per_sec, cache_rss_mb
        try:
            await asyncio.wait_for(ready_done.wait(), timeout=30.0)

            # Measure cache lookup speed across hydrated guilds/channels/members.
            guilds_list = list(bot.guilds)
            sample_pairs: list[tuple[int, int, int]] = []
            for g in guilds_list:
                ch_id = g.channels[0].id if g.channels else 0
                mem_id = g.members[0].id if g.members else 0
                sample_pairs.append((g.id, ch_id, mem_id))

            lookups = 10_000
            if sample_pairs:
                t_lk0 = now_ns()
                pair_len = len(sample_pairs)
                for i in range(lookups):
                    gid, cid, mid = sample_pairs[i % pair_len]
                    g = bot.get_guild(gid)
                    if g is not None:
                        _ = g.get_channel(cid)
                        _ = g.get_member(mid)
                t_lk1 = now_ns()
                lookup_sec = max((t_lk1 - t_lk0) / 1_000_000_000.0, 1e-9)
                lookup_ops_per_sec = round((lookups * 3) / lookup_sec, 1)

            gc.collect()
            cache_rss_mb = read_memory_mb()["rss_mb"]

            if expected_messages > 0:
                t_burst_start = now_ns()
                await asyncio.to_thread(http_post_json, f"{http_origin}/bench/start-messages")
                await asyncio.wait_for(burst_done.wait(), timeout=60.0)
            else:
                t_burst_start = now_ns()
                burst_done.set()
        finally:
            await bot.close()

    t_start = now_ns()
    driver_task = asyncio.create_task(driver())
    start_failed = False
    try:
        async with bot:
            await bot.start("BENCH_FAKE_TOKEN")
    except BaseException:
        start_failed = True
        if not driver_task.done():
            driver_task.cancel()
        raise
    finally:
        if start_failed:
            if not driver_task.done():
                driver_task.cancel()
            await asyncio.gather(driver_task, return_exceptions=True)
        else:
            await driver_task

    post_mem = read_memory_mb()
    guild_ingest_ms = ns_to_ms(t_guild_done - t_start) if t_guild_done > 0 else 0.0
    message_burst_ms = ns_to_ms(t_burst_end - t_burst_start) if t_burst_end > 0 else 0.0
    throughput = (
        expected_messages / max(message_burst_ms / 1000.0, 1e-9)
        if expected_messages > 0 and message_burst_ms > 0
        else 0.0
    )

    channels_cached = sum(len(g.channels) for g in bot.guilds)
    members_cached = sum(len(g.members) for g in bot.guilds)

    emit_result(
        {
            "target": "python",
            "suite": "gateway",
            "library_version": getattr(discord, "__version__", "unknown"),
            "runtime_version": f"Python {platform.python_version()}",
            "cache_mode": cache_mode,
            "message_cache_limit": message_cache_limit if cache_mode == "aligned" else bot.max_messages,
            "transport": "zlib-stream",
            "guilds_expected": expected_guilds,
            "guilds_cached": guild_count,
            "channels_cached": channels_cached,
            "members_cached": members_cached,
            "messages_expected": expected_messages,
            "messages_received": msg_count,
            "guild_ingest_ms": round(guild_ingest_ms, 3),
            "cache_lookup_ops_per_sec": lookup_ops_per_sec,
            "cache_rss_mb": cache_rss_mb,
            "message_burst_ms": round(message_burst_ms, 3),
            "message_throughput_eps": round(throughput, 1),
            "post_burst_rss_mb": post_mem["rss_mb"],
            "peak_rss_mb": post_mem["peak_rss_mb"],
        }
    )


if __name__ == "__main__":
    asyncio.run(run())
