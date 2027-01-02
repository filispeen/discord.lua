#!/usr/bin/env python3
"""Unified benchmark runner comparing discord.py, discord.js, discord.lua, and Discordia."""

from __future__ import annotations

import argparse
import asyncio
import hashlib
import json
import math
import os
import platform
import shutil
import statistics
import subprocess
import sys
import threading
import time
import zlib
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

BENCH_DIR = Path(__file__).resolve().parent
REPO_ROOT = BENCH_DIR.parent
if str(BENCH_DIR) not in sys.path:
    sys.path.insert(0, str(BENCH_DIR))

from mock_server import MockConfig, MockDiscordServer  # noqa: E402

BENCH_MARKER = "BENCH_RESULT:"
ALL_TARGETS = ("python", "js", "lua", "discordia")
ALL_SUITES = ("startup", "gateway", "micro", "live")
TARGET_LABELS = {
    "python": "discord.py",
    "js": "discord.js",
    "lua": "discord.lua",
    "discordia": "Discordia",
}

# Approximate relative single-thread performance scores for common GitHub Actions / Azure CPUs
# (normalized to AMD EPYC 7763 = 100.0). Ordered from most specific to least specific.
CPU_BENCHMARK_TABLE: tuple[tuple[str, float, str], ...] = (
    ("epyc 9v74", 142.0, "AMD EPYC 9V74"),
    ("epyc 9754", 142.0, "AMD EPYC 9754"),
    ("epyc 9654", 142.0, "AMD EPYC 9654"),
    ("xeon(r) platinum 8573c", 138.0, "Intel Xeon Platinum 8573C"),
    ("cobalt 100", 112.0, "Microsoft Cobalt 100"),
    ("neoverse-n2", 112.0, "ARM Neoverse-N2"),
    ("epyc 7763", 100.0, "AMD EPYC 7763"),
    ("epyc 7v13", 100.0, "AMD EPYC 7V13"),
    ("xeon(r) platinum 8370c", 97.0, "Intel Xeon Platinum 8370C"),
    ("epyc 7452", 90.0, "AMD EPYC 7452"),
    ("epyc 7v12", 86.0, "AMD EPYC 7V12"),
    ("xeon(r) platinum 8272cl", 83.0, "Intel Xeon Platinum 8272CL"),
    ("xeon(r) platinum 8171m", 78.0, "Intel Xeon Platinum 8171M"),
    ("xeon(r) cpu e5-2673 v4", 66.0, "Intel Xeon E5-2673 v4"),
    ("xeon(r) cpu e5-2673 v3", 62.0, "Intel Xeon E5-2673 v3"),
)


def percentile(values: list[float], pct: float) -> float:
    if not values:
        return 0.0
    ordered = sorted(values)
    idx = min(len(ordered) - 1, max(0, int(math.ceil((pct / 100.0) * len(ordered))) - 1))
    return ordered[idx]


def lookup_cpu_ref_score(cpu_model: str) -> tuple[float | None, str | None]:
    lowered = cpu_model.lower()
    for needle, score, label in CPU_BENCHMARK_TABLE:
        if needle in lowered:
            return score, label
    return None, None


def measure_cpu_calibration() -> dict[str, float]:
    """Run a quick deterministic single-thread calibration workload (ALU + JSON + zlib/sha256)."""
    t0 = time.perf_counter_ns()

    # 1. Integer ALU loop
    acc = 0
    for i in range(400_000):
        acc = (acc * 1664525 + i + 1013904223) & 0xFFFFFFFF
    t_alu = time.perf_counter_ns()

    # 2. JSON encode/decode loop
    payload = {
        "id": "600000000000000001",
        "content": "cpu calibration payload " * 4,
        "author": {"id": "500000000000000001", "username": "calib", "flags": acc & 0xFF},
        "items": list(range(20)),
    }
    encoded = ""
    for _ in range(2_500):
        encoded = json.dumps(payload, separators=(",", ":"))
        _ = json.loads(encoded)
    t_json = time.perf_counter_ns()

    # 3. zlib + sha256 loop
    blob = (encoded * 8).encode("utf-8")
    digest = b""
    for _ in range(250):
        compressed = zlib.compress(blob, level=1)
        digest = hashlib.sha256(compressed).digest()
    t_hash = time.perf_counter_ns()

    # Reference baseline times (ms) scaled so a typical modern server core scores ~1000.
    alu_ms = max((t_alu - t0) / 1_000_000.0, 1e-3)
    json_ms = max((t_json - t_alu) / 1_000_000.0, 1e-3)
    hash_ms = max((t_hash - t_json) / 1_000_000.0, 1e-3)
    elapsed_ms = (t_hash - t0) / 1_000_000.0

    # Keep digest referenced so nothing is dead-code eliminated.
    if not digest:
        raise RuntimeError("calibration failed")

    # Geometric mean of normalized component speeds (35ms / 25ms / 10ms baselines -> ~1000 score).
    score = 1000.0 * ((35.0 / alu_ms) * (25.0 / json_ms) * (10.0 / hash_ms)) ** (1.0 / 3.0)
    return {"score": round(score, 1), "elapsed_ms": round(elapsed_ms, 2)}


def detect_host_info() -> dict[str, Any]:
    cpu_model = platform.processor() or "unknown"
    mem_total_mb = None
    try:
        with open("/proc/cpuinfo", "r", encoding="utf-8") as fh:
            for line in fh:
                if line.startswith("model name"):
                    cpu_model = line.split(":", 1)[1].strip()
                    break
    except OSError:
        pass
    try:
        with open("/proc/meminfo", "r", encoding="utf-8") as fh:
            for line in fh:
                if line.startswith("MemTotal:"):
                    mem_total_mb = round(int(line.split()[1]) / 1024.0, 1)
                    break
    except OSError:
        pass
    cpu_ref_score, cpu_ref_match = lookup_cpu_ref_score(cpu_model)
    calib = measure_cpu_calibration()
    return {
        "os": f"{platform.system()} {platform.release()} ({platform.machine()})",
        "cpu_model": cpu_model,
        "cpu_count": os.cpu_count(),
        "memory_total_mb": mem_total_mb,
        "timestamp_utc": datetime.now(timezone.utc).isoformat(),
        "cpu_ref_score": cpu_ref_score,
        "cpu_ref_match": cpu_ref_match,
        "cpu_calib_score": calib["score"],
        "cpu_calib_ms": calib["elapsed_ms"],
    }


def resolve_python_bin(explicit: str) -> str | None:
    if explicit:
        return shutil.which(explicit) or (explicit if Path(explicit).exists() else None)
    venv_py = BENCH_DIR / "python" / ".venv" / "bin" / "python"
    if venv_py.exists():
        return str(venv_py)
    return sys.executable


def resolve_node_bin(explicit: str) -> str | None:
    if explicit:
        return shutil.which(explicit) or (explicit if Path(explicit).exists() else None)
    return shutil.which("node")


def resolve_luvit_bin(explicit: str) -> str | None:
    if explicit:
        return shutil.which(explicit) or (explicit if Path(explicit).exists() else None)
    found = shutil.which("luvit")
    if found:
        return found
    local = Path.home() / ".local" / "luvit" / "luvit"
    if local.exists():
        return str(local)
    return None


def check_target(target: str, python_bin: str | None, node_bin: str | None, luvit_bin: str | None) -> tuple[bool, str, str | None]:
    if target == "python":
        if not python_bin:
            return False, "Python executable not found", None
        proc = subprocess.run(
            [python_bin, "-c", "import discord; print(discord.__version__)"],
            capture_output=True,
            text=True,
            timeout=15,
        )
        if proc.returncode != 0:
            return (
                False,
                "discord.py not installed. Run: python3 -m venv benchmarks/python/.venv && "
                "benchmarks/python/.venv/bin/pip install -r benchmarks/python/requirements.txt",
                python_bin,
            )
        return True, f"discord.py {proc.stdout.strip()}", python_bin

    if target == "js":
        if not node_bin:
            return False, "Node.js executable not found", None
        js_dir = BENCH_DIR / "js"
        if not (js_dir / "node_modules" / "discord.js").exists():
            return False, "discord.js not installed. Run: npm --prefix benchmarks/js install", node_bin
        proc = subprocess.run(
            [node_bin, "-e", "import('discord.js').then(m => console.log(m.version))"],
            cwd=js_dir,
            capture_output=True,
            text=True,
            timeout=15,
        )
        if proc.returncode != 0:
            return False, "discord.js failed to load. Run: npm --prefix benchmarks/js install", node_bin
        return True, f"discord.js {proc.stdout.strip()}", node_bin

    if target == "lua":
        if not luvit_bin:
            return (
                False,
                "Luvit not found. Install via https://github.com/luvit/lit/raw/master/get-lit.sh "
                "or pass --luvit-bin /path/to/luvit",
                None,
            )
        if not (REPO_ROOT / "deps").exists():
            return False, "Luvit deps/ missing. Run: lit install (in repo root)", luvit_bin
        return True, f"discord.lua via {luvit_bin}", luvit_bin

    if target == "discordia":
        if not luvit_bin:
            return (
                False,
                "Luvit not found. Install via https://github.com/luvit/lit/raw/master/get-lit.sh "
                "or pass --luvit-bin /path/to/luvit",
                None,
            )
        if not (BENCH_DIR / "discordia" / "deps" / "discordia").exists():
            return (
                False,
                "Discordia not installed. Run: (cd benchmarks/discordia && lit install)",
                luvit_bin,
            )
        return True, f"Discordia via {luvit_bin}", luvit_bin

    return False, f"Unknown target: {target}", None


def target_command(target: str, binary: str, suite: str) -> tuple[list[str], Path]:
    if target == "python":
        return [binary, str(BENCH_DIR / "python" / f"bench_{suite}.py")], REPO_ROOT
    if target == "js":
        return [binary, str(BENCH_DIR / "js" / f"bench_{suite}.mjs")], BENCH_DIR / "js"
    if target == "lua":
        return [binary, str(BENCH_DIR / "lua" / f"bench_{suite}.lua")], REPO_ROOT
    if target == "discordia":
        return [binary, str(BENCH_DIR / "discordia" / f"bench_{suite}.lua")], BENCH_DIR / "discordia"
    raise ValueError(f"Unsupported target: {target}")


def parse_bench_marker(stdout: str) -> dict[str, Any]:
    for line in reversed(stdout.splitlines()):
        if line.startswith(BENCH_MARKER):
            return json.loads(line[len(BENCH_MARKER) :])
    raise RuntimeError("No BENCH_RESULT marker found in subprocess output")


def run_subprocess(
    cmd: list[str],
    cwd: Path,
    env: dict[str, str],
    timeout: int = 120,
) -> tuple[dict[str, Any], float]:
    t0 = time.perf_counter_ns()
    proc = subprocess.run(cmd, cwd=cwd, env=env, capture_output=True, text=True, timeout=timeout)
    wall_ms = (time.perf_counter_ns() - t0) / 1_000_000.0
    if proc.returncode != 0:
        detail = (proc.stderr or proc.stdout).strip()
        raise RuntimeError(f"Command failed (rc={proc.returncode}): {' '.join(cmd)}\n{detail}")
    return parse_bench_marker(proc.stdout), round(wall_ms, 3)


class MockServerThread:
    def __init__(self, config: MockConfig) -> None:
        self.config = config
        self._loop: asyncio.AbstractEventLoop | None = None
        self._server: MockDiscordServer | None = None
        self._thread: threading.Thread | None = None
        self._ready = threading.Event()
        self._error: BaseException | None = None

    @property
    def http_base_v10(self) -> str:
        assert self._server is not None
        return self._server.http_base_v10

    def start(self) -> None:
        def _runner() -> None:
            loop = asyncio.new_event_loop()
            self._loop = loop
            asyncio.set_event_loop(loop)
            server = MockDiscordServer(self.config)
            self._server = server
            try:
                loop.run_until_complete(server.start())
                self._ready.set()
                loop.run_forever()
            except BaseException as exc:  # pragma: no cover
                self._error = exc
                self._ready.set()
            finally:
                try:
                    loop.run_until_complete(server.stop())
                finally:
                    loop.close()

        self._thread = threading.Thread(target=_runner, name="mock-discord-server", daemon=True)
        self._thread.start()
        self._ready.wait(timeout=10.0)
        if self._error is not None:
            raise RuntimeError(f"Failed to start mock server: {self._error}") from self._error

    def reset_state(self) -> None:
        if self._loop and self._server:
            self._loop.call_soon_threadsafe(self._server.reset_state)
            time.sleep(0.05)

    def stop(self) -> None:
        if self._loop and self._loop.is_running():
            self._loop.call_soon_threadsafe(self._loop.stop)
        if self._thread:
            self._thread.join(timeout=5.0)


def fmt_num(val: Any, suffix: str = "") -> str:
    if val is None:
        return "—"
    if isinstance(val, bool):
        return "yes" if val else "no"
    if isinstance(val, float):
        if val >= 1000:
            return f"{val:,.1f}{suffix}"
        return f"{val:.2f}{suffix}"
    if isinstance(val, int):
        return f"{val:,}{suffix}"
    return str(val)


def _best_target(values_by_target: dict[str, Any], *, lower_is_better: bool) -> str | None:
    numeric: dict[str, float] = {}
    for target, val in values_by_target.items():
        if isinstance(val, (int, float)) and not isinstance(val, bool):
            numeric[target] = float(val)
    if len(numeric) < 2:
        return None
    if lower_is_better:
        return min(numeric, key=lambda t: numeric[t])
    return max(numeric, key=lambda t: numeric[t])


def _fmt_metric_cell(val: Any, is_best: bool, suffix: str = "") -> str:
    formatted = fmt_num(val, suffix)
    if is_best and formatted != "—":
        return f"**{formatted}**"
    return formatted


def _build_highlights(targets: list[str], results: dict[str, dict[str, Any]]) -> list[str]:
    specs: list[tuple[str, str, bool, str, Any]] = [
        (
            "Cold start",
            "ms",
            True,
            "faster",
            lambda t: results.get("startup", {}).get(t, {}).get("total_cold_start_median_ms"),
        ),
        (
            "Baseline RSS",
            "MB",
            True,
            "less RAM",
            lambda t: results.get("startup", {}).get(t, {}).get("baseline_rss_median_mb"),
        ),
        (
            "Guild hydration",
            "ms",
            True,
            "faster",
            lambda t: results.get("gateway", {}).get(t, {}).get("guild_ingest_ms"),
        ),
        (
            "Gateway throughput",
            "ev/s",
            False,
            "faster",
            lambda t: results.get("gateway", {}).get(t, {}).get("message_throughput_eps"),
        ),
        (
            "Gateway peak RSS",
            "MB",
            True,
            "less RAM",
            lambda t: results.get("gateway", {}).get(t, {}).get("peak_rss_mb"),
        ),
        (
            "Embed build + JSON",
            "ops/s",
            False,
            "faster",
            lambda t: results.get("micro", {}).get(t, {}).get("metrics", {}).get("embed_build_serialize", {}).get("ops_per_sec"),
        ),
        (
            "Message parse",
            "ops/s",
            False,
            "faster",
            lambda t: results.get("micro", {}).get(t, {}).get("metrics", {}).get("model_parse_message", {}).get("ops_per_sec"),
        ),
        (
            "REST concurrent",
            "req/s",
            False,
            "faster",
            lambda t: results.get("micro", {}).get(t, {}).get("metrics", {}).get("rest_concurrent", {}).get("ops_per_sec"),
        ),
    ]

    rows: list[str] = []
    for label, unit, lower_is_better, word, getter in specs:
        numeric: list[tuple[str, float]] = []
        for t in targets:
            val = getter(t)
            if isinstance(val, (int, float)) and not isinstance(val, bool) and val > 0:
                numeric.append((t, float(val)))
        if len(numeric) < 2:
            continue
        numeric.sort(key=lambda item: item[1], reverse=not lower_is_better)
        win_t, win_val = numeric[0]
        run_t, run_val = numeric[1]
        ratio = (run_val / win_val) if lower_is_better else (win_val / run_val)
        rows.append(
            f"| {label} | **{TARGET_LABELS[win_t]}** | **{fmt_num(win_val, f' {unit}')}** "
            f"| {TARGET_LABELS[run_t]} ({fmt_num(run_val, f' {unit}')}) | {ratio:.2f}x {word} |"
        )

    if not rows:
        return []
    return [
        "## Highlights",
        "",
        "| Metric | Winner | Best | Runner-up | Advantage |",
        "| :--- | :--- | ---: | ---: | ---: |",
        *rows,
        "",
    ]


def _build_environment_section(report: dict[str, Any]) -> list[str]:
    mode = report.get("execution_mode", "sync")
    host = report["host"]
    params = report["params"]
    targets = report.get("targets", [])
    target_hosts: dict[str, dict[str, Any]] = report.get("target_hosts") or {}
    lines: list[str] = []

    if mode == "parallel" and target_hosts:
        lines.append("## Environment & Per-Target CPU")
        lines.append("")
        lines.append(f"- **Execution mode:** `parallel` (separate runners via matrix)")
        lines.append(f"- **Timestamp (UTC):** {host['timestamp_utc']}")
        lines.append(
            f"- **Params:** startup_runs={params['startup_runs']}, guilds={params['guilds']}, "
            f"channels/guild={params['channels_per_guild']}, roles/guild={params['roles_per_guild']}, "
            f"members/guild={params['members_per_guild']}, messages={params['messages']}, "
            f"cache_mode={params['cache_mode']}, micro_scale={params['micro_scale']}"
        )
        lines.append("")
        lines.append("| Library | CPU Model | Cores | Ref CPU Score | Live Calib Score | OS |")
        lines.append("| :--- | :--- | ---: | ---: | ---: | :--- |")
        seen_cpus: set[str] = set()
        for t in targets:
            th = target_hosts.get(t)
            if not th:
                continue
            cpu = str(th.get("cpu_model", "unknown"))
            seen_cpus.add(cpu)
            ref_score = th.get("cpu_ref_score")
            ref_text = f"{ref_score:.1f}" if isinstance(ref_score, (int, float)) else "—"
            calib_score = th.get("cpu_calib_score")
            calib_text = f"{calib_score:,.1f}" if isinstance(calib_score, (int, float)) else "—"
            lines.append(
                f"| {TARGET_LABELS[t]} | {cpu} | {th.get('cpu_count', '—')} "
                f"| {ref_text} | {calib_text} | {th.get('os', '—')} |"
            )
        lines.append("")
        if len(seen_cpus) == 1:
            lines.append("> ✅ All parallel runners used the same CPU model.")
        elif len(seen_cpus) > 1:
            lines.append(
                "> ⚠️ Parallel runners used different CPU models — raw numbers are not apples-to-apples; "
                "see **CPU-Normalized Comparison (Estimated)** below."
            )
        lines.append("")
        return lines

    lines.append("## Environment & CPU")
    lines.append("")
    lines.append(f"- **Execution mode:** `{mode}` (single shared VM, sequential)")
    lines.append(f"- **Timestamp (UTC):** {host['timestamp_utc']}")
    lines.append(f"- **OS:** {host['os']}")
    lines.append(f"- **CPU:** {host['cpu_model']} ({host['cpu_count']} cores)")
    ref_score = host.get("cpu_ref_score")
    ref_match = host.get("cpu_ref_match")
    if isinstance(ref_score, (int, float)):
        lines.append(f"- **Reference CPU score:** {ref_score:.1f} ({ref_match}, AMD EPYC 7763 = 100.0)")
    else:
        lines.append("- **Reference CPU score:** — (unlisted model)")
    calib_score = host.get("cpu_calib_score")
    if isinstance(calib_score, (int, float)):
        lines.append(f"- **Live single-thread calibration score:** {calib_score:,.1f} ({host.get('cpu_calib_ms', '—')} ms)")
    lines.append(f"- **RAM:** {host['memory_total_mb']} MB")
    lines.append(
        f"- **Params:** startup_runs={params['startup_runs']}, guilds={params['guilds']}, "
        f"channels/guild={params['channels_per_guild']}, roles/guild={params['roles_per_guild']}, "
        f"members/guild={params['members_per_guild']}, messages={params['messages']}, "
        f"cache_mode={params['cache_mode']}, micro_scale={params['micro_scale']}"
    )
    lines.append("")
    return lines


def _build_cpu_normalized_section(report: dict[str, Any]) -> list[str]:
    if report.get("execution_mode") != "parallel":
        return []
    targets = report.get("targets", [])
    target_hosts: dict[str, dict[str, Any]] = report.get("target_hosts") or {}
    results = report.get("results", {})
    active = [t for t in targets if t in target_hosts]
    if len(active) < 2:
        return []

    seen_cpus = {str(target_hosts[t].get("cpu_model", "unknown")) for t in active}
    all_have_ref = all(
        isinstance(target_hosts[t].get("cpu_ref_score"), (int, float))
        and float(target_hosts[t]["cpu_ref_score"]) > 0
        for t in active
    )
    all_have_calib = all(
        isinstance(target_hosts[t].get("cpu_calib_score"), (int, float))
        and float(target_hosts[t]["cpu_calib_score"]) > 0
        for t in active
    )

    if all_have_ref and len(seen_cpus) > 1:
        basis_name = "reference CPU single-thread benchmark scores (AMD EPYC 7763 = 100.0)"
        scores = {t: float(target_hosts[t]["cpu_ref_score"]) for t in active}
    elif all_have_calib:
        basis_name = "live single-thread calibration score"
        scores = {t: float(target_hosts[t]["cpu_calib_score"]) for t in active}
    else:
        return []

    s_ref = max(scores.values())
    calib_scores = {
        t: float(target_hosts[t]["cpu_calib_score"])
        for t in active
        if isinstance(target_hosts[t].get("cpu_calib_score"), (int, float))
        and float(target_hosts[t]["cpu_calib_score"]) > 0
    }
    calib_ref = max(calib_scores.values()) if calib_scores else None

    lines: list[str] = [
        "## CPU-Normalized Comparison (Estimated)",
        "",
        f"- **Basis:** {basis_name} (normalized to fastest runner `S_ref = {s_ref:,.1f}`)",
        "- **Formulas:** latency `raw × (S_target / S_ref)`, throughput `raw × (S_ref / S_target)`",
        "- **Caveat:** Approximate mathematical estimate for CPU-bound metrics only; RSS/RAM and live network latency are excluded.",
        "",
        "| Library | CPU Model | Score Used | Factor vs Ref | Live Calib Ratio |",
        "| :--- | :--- | ---: | ---: | ---: |",
    ]
    for t in active:
        factor = s_ref / scores[t]
        calib_ratio = f"{calib_ref / calib_scores[t]:.3f}x" if (calib_ref and t in calib_scores) else "—"
        lines.append(
            f"| {TARGET_LABELS[t]} | {target_hosts[t].get('cpu_model', 'unknown')} "
            f"| {scores[t]:,.1f} | {factor:.3f}x | {calib_ratio} |"
        )
    lines.append("")

    metric_specs: list[tuple[str, bool, Any]] = [
        (
            "Cold start (ms, est.)",
            True,
            lambda t: results.get("startup", {}).get(t, {}).get("total_cold_start_median_ms"),
        ),
        (
            "Guild hydration (ms, est.)",
            True,
            lambda t: results.get("gateway", {}).get(t, {}).get("guild_ingest_ms"),
        ),
        (
            "Gateway throughput (ev/s, est.)",
            False,
            lambda t: results.get("gateway", {}).get(t, {}).get("message_throughput_eps"),
        ),
        (
            "Embed build + JSON (ops/s, est.)",
            False,
            lambda t: results.get("micro", {}).get(t, {}).get("metrics", {}).get("embed_build_serialize", {}).get("ops_per_sec"),
        ),
        (
            "UI View/Components + JSON (ops/s, est.)",
            False,
            lambda t: results.get("micro", {}).get(t, {}).get("metrics", {}).get("ui_components_serialize", {}).get("ops_per_sec"),
        ),
        (
            "Message parse (ops/s, est.)",
            False,
            lambda t: results.get("micro", {}).get(t, {}).get("metrics", {}).get("model_parse_message", {}).get("ops_per_sec"),
        ),
        (
            "Prefix command dispatch (ops/s, est.)",
            False,
            lambda t: results.get("micro", {}).get(t, {}).get("metrics", {}).get("prefix_command_dispatch", {}).get("ops_per_sec"),
        ),
        (
            "REST concurrent=10 (req/s, est.)",
            False,
            lambda t: results.get("micro", {}).get(t, {}).get("metrics", {}).get("rest_concurrent", {}).get("ops_per_sec"),
        ),
    ]

    norm_rows: list[str] = []
    for label, lower_is_better, getter in metric_specs:
        adj: dict[str, float | None] = {}
        for t in active:
            raw = getter(t)
            if isinstance(raw, (int, float)) and not isinstance(raw, bool):
                adj[t] = (float(raw) * (scores[t] / s_ref)) if lower_is_better else (float(raw) * (s_ref / scores[t]))
            else:
                adj[t] = None
        if sum(1 for v in adj.values() if v is not None) < 2:
            continue
        winner = _best_target(adj, lower_is_better=lower_is_better)
        cells = [_fmt_metric_cell(adj[t], t == winner) for t in active]
        norm_rows.append(f"| {label} | " + " | ".join(cells) + " |")

    if norm_rows:
        lines.append("| Metric | " + " | ".join(TARGET_LABELS[t] for t in active) + " |")
        lines.append("| :--- | " + " | ".join("---:" for _ in active) + " |")
        lines.extend(norm_rows)
        lines.append("")

    return lines


def merge_reports(merge_dir: Path) -> dict[str, Any]:
    files = sorted(merge_dir.rglob("latest.json"))
    if not files:
        raise RuntimeError(f"No latest.json files found under {merge_dir}")

    merged_results: dict[str, dict[str, Any]] = {}
    target_hosts: dict[str, dict[str, Any]] = {}
    errors: list[str] = []
    present_targets: set[str] = set()
    params: dict[str, Any] = {}
    fallback_host: dict[str, Any] | None = None

    for path in files:
        data = json.loads(path.read_text(encoding="utf-8"))
        if not params and data.get("params"):
            params = data["params"]
        if fallback_host is None and data.get("host"):
            fallback_host = data["host"]
        part_hosts = data.get("target_hosts") or {}
        for t in data.get("targets", []):
            present_targets.add(t)
            if t in part_hosts:
                target_hosts[t] = part_hosts[t]
            elif data.get("host"):
                target_hosts[t] = data["host"]
        for suite_name, suite_data in (data.get("results") or {}).items():
            if not isinstance(suite_data, dict):
                continue
            merged_results.setdefault(suite_name, {}).update(suite_data)
        for err in data.get("errors") or []:
            errors.append(str(err))

    ordered_targets = [t for t in ALL_TARGETS if t in present_targets]
    for t in sorted(present_targets):
        if t not in ordered_targets:
            ordered_targets.append(t)

    if fallback_host is None:
        fallback_host = detect_host_info()

    return {
        "execution_mode": "parallel",
        "host": fallback_host,
        "target_hosts": target_hosts,
        "params": params,
        "targets": ordered_targets,
        "results": merged_results,
        "errors": errors,
    }


def render_markdown_report(report: dict[str, Any]) -> str:
    lines: list[str] = []
    lines.append("# Discord Library Benchmark Report")
    lines.append("")
    lines.extend(_build_environment_section(report))

    targets = report["targets"]
    results = report["results"]

    lines.extend(_build_highlights(targets, results))
    lines.extend(_build_cpu_normalized_section(report))

    if "startup" in results and results["startup"]:
        active_startup = [t for t in targets if t in results["startup"]]
        best_cold = _best_target(
            {t: results["startup"][t].get("total_cold_start_median_ms") for t in active_startup},
            lower_is_better=True,
        )
        best_imp = _best_target(
            {t: results["startup"][t].get("import_median_ms") for t in active_startup},
            lower_is_better=True,
        )
        best_init = _best_target(
            {t: results["startup"][t].get("init_median_ms") for t in active_startup},
            lower_is_better=True,
        )
        best_rss = _best_target(
            {t: results["startup"][t].get("baseline_rss_median_mb") for t in active_startup},
            lower_is_better=True,
        )
        best_peak = _best_target(
            {t: results["startup"][t].get("peak_rss_median_mb") for t in active_startup},
            lower_is_better=True,
        )
        lines.append("## 1. Startup & Baseline Memory (median across runs)")
        lines.append("")
        lines.append("| Library | Runtime | Cold start (ms) | Import (ms) | Init (ms) | RSS (MB) | Peak RSS (MB) |")
        lines.append("| :--- | :--- | ---: | ---: | ---: | ---: | ---: |")
        for t in active_startup:
            row = results["startup"][t]
            lines.append(
                f"| {TARGET_LABELS[t]} | {row.get('runtime_version', '—')} "
                f"| {_fmt_metric_cell(row.get('total_cold_start_median_ms'), t == best_cold)} "
                f"| {_fmt_metric_cell(row.get('import_median_ms'), t == best_imp)} "
                f"| {_fmt_metric_cell(row.get('init_median_ms'), t == best_init)} "
                f"| {_fmt_metric_cell(row.get('baseline_rss_median_mb'), t == best_rss)} "
                f"| {_fmt_metric_cell(row.get('peak_rss_median_mb'), t == best_peak)} |"
            )
        lines.append("")

    if "gateway" in results and results["gateway"]:
        active_gw = [t for t in targets if t in results["gateway"]]
        best_ingest = _best_target(
            {t: results["gateway"][t].get("guild_ingest_ms") for t in active_gw},
            lower_is_better=True,
        )
        best_lookup = _best_target(
            {t: results["gateway"][t].get("cache_lookup_ops_per_sec") for t in active_gw},
            lower_is_better=False,
        )
        best_cache_rss = _best_target(
            {t: results["gateway"][t].get("cache_rss_mb") for t in active_gw},
            lower_is_better=True,
        )
        best_burst = _best_target(
            {t: results["gateway"][t].get("message_burst_ms") for t in active_gw},
            lower_is_better=True,
        )
        best_eps = _best_target(
            {t: results["gateway"][t].get("message_throughput_eps") for t in active_gw},
            lower_is_better=False,
        )
        best_post_rss = _best_target(
            {t: results["gateway"][t].get("post_burst_rss_mb") for t in active_gw},
            lower_is_better=True,
        )
        best_gw_peak = _best_target(
            {t: results["gateway"][t].get("peak_rss_mb") for t in active_gw},
            lower_is_better=True,
        )
        lines.append("## 2. Mock Gateway Hydration, Cache & MESSAGE_CREATE Burst")
        lines.append("")
        lines.append("| Library | Transport | Guild ingest (ms) | Cache lookups (ops/s) | Cache RSS (MB) | Burst (ms) | Throughput (ev/s) | Post RSS (MB) | Peak RSS (MB) |")
        lines.append("| :--- | :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |")
        for t in active_gw:
            row = results["gateway"][t]
            lines.append(
                f"| {TARGET_LABELS[t]} | {row.get('transport', '—')} "
                f"| {_fmt_metric_cell(row.get('guild_ingest_ms'), t == best_ingest)} "
                f"| {_fmt_metric_cell(row.get('cache_lookup_ops_per_sec'), t == best_lookup)} "
                f"| {_fmt_metric_cell(row.get('cache_rss_mb'), t == best_cache_rss)} "
                f"| {_fmt_metric_cell(row.get('message_burst_ms'), t == best_burst)} "
                f"| {_fmt_metric_cell(row.get('message_throughput_eps'), t == best_eps)} "
                f"| {_fmt_metric_cell(row.get('post_burst_rss_mb'), t == best_post_rss)} "
                f"| {_fmt_metric_cell(row.get('peak_rss_mb'), t == best_gw_peak)} |"
            )
        lines.append("")

    if "micro" in results and results["micro"]:
        active_micro = [t for t in targets if t in results["micro"]]
        lines.append("## 3. Microbenchmarks & Mock REST")
        lines.append("")
        lines.append("| Metric | " + " | ".join(TARGET_LABELS[t] for t in active_micro) + " |")
        lines.append("| :--- | " + " | ".join("---:" for _ in active_micro) + " |")
        metric_specs = [
            ("embed_build_serialize", "Embed build + JSON (ops/s)", "ops_per_sec", False),
            ("ui_components_serialize", "UI View/Components + JSON (ops/s)", "ops_per_sec", False),
            ("model_parse_message", "Message JSON -> model (ops/s)", "ops_per_sec", False),
            ("prefix_command_dispatch", "Prefix command dispatch (ops/s)", "ops_per_sec", False),
            ("rest_sequential", "REST POST sequential (req/s)", "ops_per_sec", False),
            ("rest_concurrent", "REST POST concurrent=10 (req/s)", "ops_per_sec", False),
        ]
        for key, label, field, lower_is_better in metric_specs:
            row_vals = {
                t: (results["micro"][t].get("metrics", {}).get(key) or {}).get(field)
                for t in active_micro
            }
            winner = _best_target(row_vals, lower_is_better=lower_is_better)
            cells = [_fmt_metric_cell(row_vals[t], t == winner) for t in active_micro]
            lines.append(f"| {label} | " + " | ".join(cells) + " |")

        rl_vals = []
        for t in active_micro:
            m = results["micro"][t].get("metrics", {}).get("rest_429_recovery")
            if m:
                rl_vals.append(f"{'OK' if m.get('ok') else 'FAIL'} ({fmt_num(m.get('elapsed_ms'), ' ms')})")
            else:
                rl_vals.append("—")
        lines.append("| REST 429 retry recovery | " + " | ".join(rl_vals) + " |")
        lines.append("")

    if "live" in results and results["live"]:
        active_live = [t for t in targets if t in results["live"]]
        best_ready = _best_target(
            {t: results["live"][t].get("connect_to_ready_ms") for t in active_live},
            lower_is_better=True,
        )
        best_ready_rss = _best_target(
            {t: results["live"][t].get("ready_rss_mb") for t in active_live},
            lower_is_better=True,
        )
        best_live_peak = _best_target(
            {t: results["live"][t].get("peak_rss_mb") for t in active_live},
            lower_is_better=True,
        )
        best_ping = _best_target(
            {t: results["live"][t].get("gateway_ping_ms") for t in active_live},
            lower_is_better=True,
        )
        best_rest_med = _best_target(
            {t: results["live"][t].get("rest_me_median_ms") for t in active_live},
            lower_is_better=True,
        )
        best_rest_p95 = _best_target(
            {t: results["live"][t].get("rest_me_p95_ms") for t in active_live},
            lower_is_better=True,
        )
        lines.append("## 4. Live Discord API")
        lines.append("")
        lines.append("| Library | Ready (ms) | Ready RSS (MB) | Peak RSS (MB) | Guilds | Channels | GW Ping (ms) | REST /users/@me med (ms) | p95 (ms) |")
        lines.append("| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |")
        for t in active_live:
            row = results["live"][t]
            lines.append(
                f"| {TARGET_LABELS[t]} "
                f"| {_fmt_metric_cell(row.get('connect_to_ready_ms'), t == best_ready)} "
                f"| {_fmt_metric_cell(row.get('ready_rss_mb'), t == best_ready_rss)} "
                f"| {_fmt_metric_cell(row.get('peak_rss_mb'), t == best_live_peak)} "
                f"| {fmt_num(row.get('guilds_cached'))} "
                f"| {fmt_num(row.get('channels_cached'))} "
                f"| {_fmt_metric_cell(row.get('gateway_ping_ms'), t == best_ping)} "
                f"| {_fmt_metric_cell(row.get('rest_me_median_ms'), t == best_rest_med)} "
                f"| {_fmt_metric_cell(row.get('rest_me_p95_ms'), t == best_rest_p95)} |"
            )
        lines.append("")

    notes: list[str] = []
    for t in targets:
        gw_note = results.get("gateway", {}).get(t, {}).get("note")
        if gw_note:
            notes.append(f"**{TARGET_LABELS[t]} (gateway):** {gw_note}")
        micro_metrics = results.get("micro", {}).get(t, {}).get("metrics", {})
        for metric_key, metric_val in micro_metrics.items():
            if isinstance(metric_val, dict) and metric_val.get("note"):
                notes.append(f"**{TARGET_LABELS[t]} ({metric_key}):** {metric_val['note']}")
    if notes:
        lines.append("## Notes")
        lines.append("")
        for note in notes:
            lines.append(f"- {note}")
        lines.append("")

    if report.get("errors"):
        lines.append("## Errors / Skipped")
        lines.append("")
        for err in report["errors"]:
            lines.append(f"- {err}")
        lines.append("")

    return "\n".join(lines).rstrip() + "\n"


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Run benchmarks comparing discord.py, discord.js, discord.lua, and Discordia"
    )
    parser.add_argument(
        "--targets",
        default="all",
        help="Targets: all, or comma-separated python,js,lua,discordia (default: all)",
    )
    parser.add_argument(
        "--suites",
        default="startup,gateway,micro",
        help="Comma-separated suites: startup,gateway,micro,live (default: startup,gateway,micro)",
    )
    parser.add_argument(
        "--include-live",
        action="store_true",
        help="Also run the live Discord API suite (requires DISCORD_BOT_TOKEN or DISCORD_BOT_TOKEN_RAW)",
    )
    parser.add_argument("--startup-runs", type=int, default=5, help="Cold-start iterations per target")
    parser.add_argument("--guilds", type=int, default=5)
    parser.add_argument("--channels-per-guild", type=int, default=20)
    parser.add_argument("--roles-per-guild", type=int, default=15)
    parser.add_argument("--members-per-guild", type=int, default=200)
    parser.add_argument("--messages", type=int, default=5000)
    parser.add_argument("--cache-mode", choices=("aligned", "default"), default="aligned")
    parser.add_argument("--message-cache", type=int, default=1000)
    parser.add_argument("--micro-scale", type=float, default=1.0)
    parser.add_argument("--python-bin", default="")
    parser.add_argument("--node-bin", default="")
    parser.add_argument("--luvit-bin", default="")
    parser.add_argument("--mode", choices=("sync", "parallel"), default="sync", help="Execution mode recorded in report metadata")
    parser.add_argument("--merge", default="", help="Directory containing partial **/latest.json reports to merge")
    parser.add_argument("--output-dir", default=str(BENCH_DIR / "results"))
    parser.add_argument("--summary-file", default="", help="Optional file path to append the Markdown report to (e.g. $GITHUB_STEP_SUMMARY)")
    return parser.parse_args()


def expand_targets(raw: str) -> list[str]:
    expanded: list[str] = []
    for item in (t.strip().lower() for t in raw.split(",") if t.strip()):
        if item == "all":
            candidates = ALL_TARGETS
        elif item in ALL_TARGETS:
            candidates = (item,)
        else:
            raise ValueError(f"Unknown target '{item}'. Choose from: all, {', '.join(ALL_TARGETS)}")
        for candidate in candidates:
            if candidate not in expanded:
                expanded.append(candidate)
    return expanded


def _write_report_files(report: dict[str, Any], output_dir: str, summary_file: str) -> str:
    out_dir = Path(output_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    json_path = out_dir / "latest.json"
    md_path = out_dir / "latest.md"
    json_path.write_text(json.dumps(report, indent=2), encoding="utf-8")
    md_text = render_markdown_report(report)
    md_path.write_text(md_text, encoding="utf-8")
    if summary_file:
        summary_path = Path(summary_file)
        summary_path.parent.mkdir(parents=True, exist_ok=True)
        with summary_path.open("a", encoding="utf-8") as fh:
            fh.write(md_text)
    print("\n" + md_text)
    print(f"Saved: {json_path}")
    print(f"Saved: {md_path}")
    return md_text


def main() -> int:
    args = parse_args()
    if args.merge:
        merge_dir = Path(args.merge)
        report = merge_reports(merge_dir)
        _write_report_files(report, args.output_dir, args.summary_file)
        return 0
    try:
        requested_targets = expand_targets(args.targets)
    except ValueError as exc:
        print(str(exc), file=sys.stderr)
        return 2

    requested_suites = [s.strip().lower() for s in args.suites.split(",") if s.strip()]
    if args.include_live and "live" not in requested_suites:
        requested_suites.append("live")
    for s in requested_suites:
        if s not in ALL_SUITES:
            print(f"Unknown suite '{s}'. Choose from: {', '.join(ALL_SUITES)}", file=sys.stderr)
            return 2

    python_bin = resolve_python_bin(args.python_bin)
    node_bin = resolve_node_bin(args.node_bin)
    luvit_bin = resolve_luvit_bin(args.luvit_bin)

    available: dict[str, str] = {}
    errors: list[str] = []
    for t in requested_targets:
        ok, info, binary = check_target(t, python_bin, node_bin, luvit_bin)
        if ok and binary:
            available[t] = binary
            print(f"[ok] {TARGET_LABELS[t]}: {info}")
        else:
            msg = f"{TARGET_LABELS[t]} skipped: {info}"
            print(f"[skip] {msg}")
            errors.append(msg)

    results: dict[str, dict[str, Any]] = {}
    exit_code = 0
    if not available:
        print("No benchmark targets are available to run.", file=sys.stderr)
        exit_code = 1
        mock_needed = False
    else:
        mock_needed = any(s in requested_suites for s in ("gateway", "micro"))
    mock_thread: MockServerThread | None = None
    if mock_needed:
        cfg = MockConfig(
            guilds=args.guilds,
            channels_per_guild=args.channels_per_guild,
            roles_per_guild=args.roles_per_guild,
            members_per_guild=args.members_per_guild,
            messages=args.messages,
        )
        mock_thread = MockServerThread(cfg)
        mock_thread.start()
        print(f"[mock] Listening on {mock_thread.http_base_v10}")

    base_env = os.environ.copy()
    base_env.update(
        {
            "BENCH_GUILDS": str(args.guilds),
            "BENCH_MESSAGES": str(args.messages),
            "BENCH_CACHE_MODE": args.cache_mode,
            "BENCH_MESSAGE_CACHE": str(args.message_cache),
            "BENCH_MICRO_SCALE": str(args.micro_scale),
        }
    )
    if mock_thread is not None:
        base_env["BENCH_HTTP_BASE"] = mock_thread.http_base_v10

    try:
        if "startup" in requested_suites:
            results["startup"] = {}
            for t, binary in available.items():
                cmd, cwd = target_command(t, binary, "startup")
                runs: list[dict[str, Any]] = []
                cold_ms_list: list[float] = []
                try:
                    for _ in range(max(1, args.startup_runs)):
                        data, wall_ms = run_subprocess(cmd, cwd, base_env, timeout=60)
                        data["total_cold_start_ms"] = wall_ms
                        runs.append(data)
                        cold_ms_list.append(wall_ms)
                    results["startup"][t] = {
                        "library_version": runs[-1].get("library_version"),
                        "runtime_version": runs[-1].get("runtime_version"),
                        "runs": len(runs),
                        "total_cold_start_median_ms": round(statistics.median(cold_ms_list), 3),
                        "total_cold_start_p95_ms": round(percentile(cold_ms_list, 95), 3),
                        "import_median_ms": round(statistics.median([r["import_ms"] for r in runs]), 3),
                        "init_median_ms": round(statistics.median([r["init_ms"] for r in runs]), 3),
                        "baseline_rss_median_mb": round(statistics.median([r["baseline_rss_mb"] for r in runs]), 3),
                        "peak_rss_median_mb": round(statistics.median([r["peak_rss_mb"] for r in runs]), 3),
                        "raw_runs": runs,
                    }
                    print(f"[done] startup/{t}: {results['startup'][t]['total_cold_start_median_ms']} ms median")
                except Exception as exc:
                    msg = f"startup/{t} failed: {exc}"
                    print(f"[error] {msg}", file=sys.stderr)
                    errors.append(msg)
                    exit_code = 1

        if "gateway" in requested_suites and mock_thread is not None:
            results["gateway"] = {}
            for t, binary in available.items():
                mock_thread.reset_state()
                cmd, cwd = target_command(t, binary, "gateway")
                try:
                    data, wall_ms = run_subprocess(cmd, cwd, base_env, timeout=120)
                    data["wall_ms"] = wall_ms
                    results["gateway"][t] = data
                    print(f"[done] gateway/{t}: {data.get('message_throughput_eps')} ev/s")
                except Exception as exc:
                    msg = f"gateway/{t} failed: {exc}"
                    print(f"[error] {msg}", file=sys.stderr)
                    errors.append(msg)
                    exit_code = 1

        if "micro" in requested_suites:
            results["micro"] = {}
            for t, binary in available.items():
                if mock_thread is not None:
                    mock_thread.reset_state()
                cmd, cwd = target_command(t, binary, "micro")
                try:
                    data, wall_ms = run_subprocess(cmd, cwd, base_env, timeout=120)
                    data["wall_ms"] = wall_ms
                    results["micro"][t] = data
                    print(f"[done] micro/{t}: wall={wall_ms} ms")
                except Exception as exc:
                    msg = f"micro/{t} failed: {exc}"
                    print(f"[error] {msg}", file=sys.stderr)
                    errors.append(msg)
                    exit_code = 1

        if "live" in requested_suites:
            token_present = bool(
                os.environ.get("DISCORD_BOT_TOKEN") or os.environ.get("DISCORD_BOT_TOKEN_RAW")
            )
            if not token_present:
                msg = "live suite skipped: DISCORD_BOT_TOKEN (or DISCORD_BOT_TOKEN_RAW) is not set"
                print(f"[skip] {msg}")
                errors.append(msg)
            else:
                results["live"] = {}
                for t, binary in available.items():
                    cmd, cwd = target_command(t, binary, "live")
                    try:
                        data, wall_ms = run_subprocess(cmd, cwd, base_env, timeout=90)
                        data["wall_ms"] = wall_ms
                        results["live"][t] = data
                        print(f"[done] live/{t}: ready={data.get('connect_to_ready_ms')} ms")
                    except Exception as exc:
                        msg = f"live/{t} failed: {exc}"
                        print(f"[error] {msg}", file=sys.stderr)
                        errors.append(msg)
                        exit_code = 1
    finally:
        if mock_thread is not None:
            mock_thread.stop()

    host_info = detect_host_info()
    target_hosts = {t: host_info for t in available.keys()}
    report = {
        "execution_mode": args.mode,
        "host": host_info,
        "target_hosts": target_hosts,
        "params": {
            "startup_runs": args.startup_runs,
            "guilds": args.guilds,
            "channels_per_guild": args.channels_per_guild,
            "roles_per_guild": args.roles_per_guild,
            "members_per_guild": args.members_per_guild,
            "messages": args.messages,
            "cache_mode": args.cache_mode,
            "message_cache": args.message_cache,
            "micro_scale": args.micro_scale,
        },
        "targets": list(available.keys()),
        "results": results,
        "errors": errors,
    }

    _write_report_files(report, args.output_dir, args.summary_file)
    return exit_code


if __name__ == "__main__":
    raise SystemExit(main())
