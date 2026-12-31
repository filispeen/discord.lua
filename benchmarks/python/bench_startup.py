"""Cold-start and baseline RSS benchmark for discord.py."""

from __future__ import annotations

import gc
import platform
import time

from common import emit_result, ns_to_ms, read_memory_mb


def main() -> None:
    t0 = time.perf_counter_ns()
    import discord
    from discord.ext import commands

    t_import = time.perf_counter_ns()

    intents = discord.Intents(
        guilds=True,
        guild_messages=True,
        message_content=True,
    )
    bot = commands.Bot(command_prefix="!", intents=intents, help_command=None)

    for idx in range(10):
        cmd_name = f"cmd_{idx}"

        async def _cmd(ctx: commands.Context[commands.Bot]) -> None:
            return None

        bot.add_command(commands.Command(_cmd, name=cmd_name))

    async def _noop(*_args: object, **_kwargs: object) -> None:
        return None

    for event_name in (
        "on_ready",
        "on_message",
        "on_guild_join",
        "on_guild_remove",
        "on_interaction",
    ):
        bot.add_listener(_noop, event_name)

    t_init = time.perf_counter_ns()
    gc.collect()
    mem = read_memory_mb()

    emit_result(
        {
            "target": "python",
            "suite": "startup",
            "library_version": getattr(discord, "__version__", "unknown"),
            "runtime_version": f"Python {platform.python_version()}",
            "import_ms": round(ns_to_ms(t_import - t0), 3),
            "init_ms": round(ns_to_ms(t_init - t_import), 3),
            "in_process_total_ms": round(ns_to_ms(t_init - t0), 3),
            "baseline_rss_mb": mem["rss_mb"],
            "peak_rss_mb": mem["peak_rss_mb"],
        }
    )


if __name__ == "__main__":
    main()
