"""Microbenchmarks (Embed, UI View, Message parse, command dispatch, mock REST) for discord.py."""

from __future__ import annotations

import asyncio
import json
import os
import platform
from typing import Any

import discord
import discord.http
from discord.ext import commands

from common import (
    emit_result,
    get_env_float,
    now_ns,
    ns_to_ms,
    read_memory_mb,
    sample_bot_user_payload,
    sample_guild_payload,
    sample_message_payload,
)


def _metric(iterations: int, elapsed_ns: int, **extra: Any) -> dict[str, Any]:
    total_ms = ns_to_ms(elapsed_ns)
    ops_per_sec = iterations / max(elapsed_ns / 1_000_000_000.0, 1e-9)
    avg_us = (elapsed_ns / 1000.0) / max(iterations, 1)
    out: dict[str, Any] = {
        "iterations": iterations,
        "total_ms": round(total_ms, 3),
        "ops_per_sec": round(ops_per_sec, 1),
        "avg_us": round(avg_us, 3),
    }
    out.update(extra)
    return out


async def run() -> None:
    scale = max(0.05, get_env_float("BENCH_MICRO_SCALE", 1.0))
    embed_iters = max(50, int(10_000 * scale))
    ui_iters = max(50, int(5_000 * scale))
    parse_iters = max(50, int(10_000 * scale))
    dispatch_iters = max(50, int(5_000 * scale))
    rest_seq_iters = max(10, int(200 * scale))
    rest_conc_iters = max(10, int(200 * scale))

    results: dict[str, Any] = {}

    # 1. Embed build + JSON serialize
    t0 = now_ns()
    last_len = 0
    for i in range(embed_iters):
        embed = (
            discord.Embed(
                title=f"Benchmark Embed {i}",
                description="Comparing Embed builder and JSON serialization overhead.",
                url="https://example.com/bench",
                color=0x5865F2,
            )
            .set_author(
                name="BenchAuthor",
                url="https://example.com",
                icon_url="https://example.com/icon.png",
            )
            .set_footer(text="Benchmark footer", icon_url="https://example.com/footer.png")
            .set_thumbnail(url="https://example.com/thumb.png")
            .set_image(url="https://example.com/image.png")
        )
        for f_idx in range(5):
            embed.add_field(name=f"Field {f_idx}", value=f"Value {f_idx}", inline=(f_idx % 2 == 0))
        last_len = len(json.dumps(embed.to_dict()))
    results["embed_build_serialize"] = _metric(embed_iters, now_ns() - t0, last_bytes=last_len)

    # 2. UI View (Buttons + Select) build + serialize
    t0 = now_ns()
    for i in range(ui_iters):
        view = discord.ui.View(timeout=None)
        view.add_item(
            discord.ui.Button(
                label="Primary",
                style=discord.ButtonStyle.primary,
                custom_id=f"btn_p_{i}",
            )
        )
        view.add_item(
            discord.ui.Button(
                label="Secondary",
                style=discord.ButtonStyle.secondary,
                custom_id=f"btn_s_{i}",
            )
        )
        view.add_item(
            discord.ui.Button(
                label="Docs",
                style=discord.ButtonStyle.link,
                url="https://example.com/docs",
            )
        )
        options = [
            discord.SelectOption(label=f"Option {o}", value=f"opt_{o}", description=f"Desc {o}")
            for o in range(5)
        ]
        view.add_item(
            discord.ui.Select(
                custom_id=f"sel_{i}",
                placeholder="Pick an option",
                min_values=1,
                max_values=1,
                options=options,
            )
        )
        last_len = len(json.dumps(view.to_components()))
    results["ui_components_serialize"] = _metric(ui_iters, now_ns() - t0, last_bytes=last_len)

    # Seed a local Bot/Guild/Channel for model parsing and prefix command dispatch.
    intents = discord.Intents(guilds=True, guild_messages=True, message_content=True)
    bot = commands.Bot(command_prefix="!", intents=intents, help_command=None)
    state = bot._connection
    state.user = discord.ClientUser(state=state, data=sample_bot_user_payload())  # type: ignore[arg-type]
    guild = discord.Guild(data=sample_guild_payload(), state=state)  # type: ignore[arg-type]
    channel = guild.channels[0]

    # 3. Raw JSON -> Message model parse
    raw_msg_json = json.dumps(sample_message_payload("Hello benchmark world!"))
    t0 = now_ns()
    for _ in range(parse_iters):
        parsed = json.loads(raw_msg_json)
        msg = discord.Message(state=state, channel=channel, data=parsed)  # type: ignore[arg-type]
        _ = msg.content
    results["model_parse_message"] = _metric(parse_iters, now_ns() - t0)

    # 4. Prefix command dispatch
    dispatch_hits = 0
    for idx in range(20):
        name = "ping" if idx == 0 else f"cmd_{idx}"

        async def _handler(ctx: commands.Context[commands.Bot], *_args: str) -> None:
            nonlocal dispatch_hits
            dispatch_hits += 1

        bot.add_command(commands.Command(_handler, name=name))

    cmd_msg_data = sample_message_payload("!ping arg1 arg2")
    cmd_msg = discord.Message(state=state, channel=channel, data=cmd_msg_data)  # type: ignore[arg-type]
    t0 = now_ns()
    for _ in range(dispatch_iters):
        ctx = await bot.get_context(cmd_msg)
        await bot.invoke(ctx)
    results["prefix_command_dispatch"] = _metric(
        dispatch_iters, now_ns() - t0, invoked=dispatch_hits
    )

    # 5. Mock REST throughput + 429 retry recovery
    http_base = os.environ.get("BENCH_HTTP_BASE", "").rstrip("/")
    if http_base:
        discord.http.Route.BASE = http_base
        http_client = discord.http.HTTPClient(asyncio.get_running_loop())
        try:
            # Prime session via static_login against mock /users/@me
            await http_client.static_login("BENCH_FAKE_TOKEN")

            channel_ids = [300_000_000_000_000_000 + i for i in range(10)]

            # 429 retry-after recovery BEFORE throughput bursts so global 50 req/s bucket is fresh
            rl_route = discord.http.Route("POST", "/channels/{channel_id}/messages", channel_id=429000)
            t0 = now_ns()
            resp = await http_client.request(rl_route, json={"content": "retry-test"})
            rl_elapsed_ms = ns_to_ms(now_ns() - t0)
            results["rest_429_recovery"] = {
                "ok": isinstance(resp, dict) and "id" in resp,
                "elapsed_ms": round(rl_elapsed_ms, 3),
            }

            # Sequential
            t0 = now_ns()
            for i in range(rest_seq_iters):
                ch_id = channel_ids[i % len(channel_ids)]
                route = discord.http.Route("POST", "/channels/{channel_id}/messages", channel_id=ch_id)
                await http_client.request(route, json={"content": "bench"})
            results["rest_sequential"] = _metric(rest_seq_iters, now_ns() - t0)

            # Concurrent (concurrency=10 across 10 channels)
            sem = asyncio.Semaphore(10)

            async def _send_one(idx: int) -> None:
                async with sem:
                    ch_id = channel_ids[idx % len(channel_ids)]
                    route = discord.http.Route("POST", "/channels/{channel_id}/messages", channel_id=ch_id)
                    await http_client.request(route, json={"content": "bench"})

            t0 = now_ns()
            await asyncio.gather(*(_send_one(i) for i in range(rest_conc_iters)))
            results["rest_concurrent"] = _metric(rest_conc_iters, now_ns() - t0, concurrency=10)
        finally:
            await http_client.close()

    mem = read_memory_mb()
    emit_result(
        {
            "target": "python",
            "suite": "micro",
            "library_version": getattr(discord, "__version__", "unknown"),
            "runtime_version": f"Python {platform.python_version()}",
            "scale": scale,
            "metrics": results,
            "rss_mb": mem["rss_mb"],
            "peak_rss_mb": mem["peak_rss_mb"],
        }
    )


if __name__ == "__main__":
    asyncio.run(run())
