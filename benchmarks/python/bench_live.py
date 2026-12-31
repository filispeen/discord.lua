"""Live Discord API benchmark for discord.py (requires DISCORD_BOT_TOKEN or DISCORD_BOT_TOKEN_RAW)."""

from __future__ import annotations

import asyncio
import math
import platform
import statistics

import discord
import discord.http

from common import emit_result, get_token, now_ns, ns_to_ms, read_memory_mb


def _percentile(values: list[float], pct: float) -> float:
    if not values:
        return 0.0
    ordered = sorted(values)
    idx = min(len(ordered) - 1, max(0, int(math.ceil((pct / 100.0) * len(ordered))) - 1))
    return ordered[idx]


async def run() -> None:
    token = get_token()
    if not token:
        emit_result(
            {
                "target": "python",
                "suite": "live",
                "error": "DISCORD_BOT_TOKEN (or DISCORD_BOT_TOKEN_RAW) is not set",
            }
        )
        raise SystemExit(1)

    intents = discord.Intents(guilds=True, guild_messages=True)
    client = discord.Client(intents=intents)
    ready_event = asyncio.Event()
    t_ready = 0

    @client.event
    async def on_ready() -> None:
        nonlocal t_ready
        if not ready_event.is_set():
            t_ready = now_ns()
            ready_event.set()

    result_payload: dict[str, object] = {}

    async def driver() -> None:
        nonlocal result_payload
        await asyncio.wait_for(ready_event.wait(), timeout=30.0)
        await asyncio.sleep(2.0)

        rest_samples_ms: list[float] = []
        route = discord.http.Route("GET", "/users/@me")
        for _ in range(5):
            r0 = now_ns()
            await client.http.request(route)
            rest_samples_ms.append(ns_to_ms(now_ns() - r0))

        mem = read_memory_mb()
        gw_ping = round(client.latency * 1000.0, 3) if math.isfinite(client.latency) else None
        result_payload = {
            "target": "python",
            "suite": "live",
            "library_version": getattr(discord, "__version__", "unknown"),
            "runtime_version": f"Python {platform.python_version()}",
            "connect_to_ready_ms": round(ns_to_ms(t_ready - t_start), 3),
            "ready_rss_mb": mem["rss_mb"],
            "peak_rss_mb": mem["peak_rss_mb"],
            "guilds_cached": len(client.guilds),
            "channels_cached": sum(len(g.channels) for g in client.guilds),
            "gateway_ping_ms": gw_ping,
            "rest_me_median_ms": round(statistics.median(rest_samples_ms), 3),
            "rest_me_p95_ms": round(_percentile(rest_samples_ms, 95), 3),
            "rest_me_samples_ms": [round(x, 3) for x in rest_samples_ms],
        }
        await client.close()

    t_start = now_ns()
    driver_task = asyncio.create_task(driver())
    try:
        async with client:
            await client.start(token)
    finally:
        if not driver_task.done():
            await driver_task

    emit_result(result_payload)


if __name__ == "__main__":
    asyncio.run(run())
