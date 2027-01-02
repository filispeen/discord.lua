<div align="center">

![discord.lua](md/wd.svg)

<p><sub>High-performance asynchronous Discord API v10 library for Lua &amp; Luvit</sub></p>

![CI](https://img.shields.io/github/actions/workflow/status/filispeen/discord.lua/ci.yml?branch=master&style=for-the-badge)
![Lint](https://img.shields.io/endpoint?url=https://gist.githubusercontent.com/filispeen/b673d810ff3949b6298d705c5fad191a/raw/lint-badge.json&style=for-the-badge)
![Tests](https://img.shields.io/endpoint?url=https://gist.githubusercontent.com/filispeen/b673d810ff3949b6298d705c5fad191a/raw/test-badge.json&style=for-the-badge)

![GitHub Release](https://img.shields.io/github/v/release/filispeen/discord.lua?style=for-the-badge)
![Lit](https://img.shields.io/badge/lit-324FFF?style=for-the-badge&logo=lit&logoColor=white)
![LuaJIT](https://img.shields.io/badge/LuaJIT-Luvit-2C2D72?style=for-the-badge&logo=lua&logoColor=white)

[![Docs](https://img.shields.io/badge/docs-online-blue?style=for-the-badge)](https://filispeen.github.io/discord.lua/)
![License](https://img.shields.io/badge/license-MIT-green?style=for-the-badge)

</div>

`discord.lua` is an asynchronous Discord API v10 library for Lua on the [Luvit](https://luvit.io/) runtime (LuaJIT + libuv). It bundles Gateway events, cache-backed models, REST with proactive per-route and global rate limiting, prefix/slash/hybrid commands, Views, Modals, Components V2, declarative cogs, voice (Opus + DAVE E2EE), and automatic sharding in a single package.

Built on Luvit coroutines and tuned for LuaJIT, `discord.lua` lets you write linear, readable Lua without `async`/`await` function coloring while delivering ~15 ms cold start, ~8 MB baseline RAM, and hot paths that outperform both `discord.py` and `discord.js`.

## Why discord.lua?

### Developer ergonomics and batteries included

- **No `async`/`await` coloring:** Luvit coroutines provide non-blocking I/O with straightforward synchronous-looking Lua code — no event-loop plumbing, promise chains, or `async def` boilerplate.
- **Complete bot framework out of the box:** Unlike `discord.js` (which leaves prefix routing, cooldowns, cogs, and hybrid commands to user code or extra packages) and `Discordia` (which has no high-level slash command, View, Modal, or Components V2 API), `discord.lua` ships with declarative cogs (`discord.cog`), typed option builders (`discord.option`), hybrid prefix + slash commands, checks, cooldowns, background tasks, wildcard interaction/modal routing, Views with timeouts, and Components V2.
- **Optional verified voice bundle:** On Linux x64 and Windows x64, setting `DISCORD_LUA_AUTO_INSTALL=1` before the first `require("discord.lua")` (or running `install.lua`) automatically downloads and verifies the native voice bundle (`libsodium`, `libopus`, `libdave`, `ffmpeg`, `ffprobe`, plus `libssp-0.dll` on Windows).
- **Tiny footprint for cheap hosting:** ~8.3 MB baseline RSS and ~21.3 MB peak RSS under a 5,000-message burst — roughly **2.5× to 6× less RAM** than `discord.py` (~52 MB) and `discord.js` (~130 MB), ideal for micro-VPS instances and multi-bot hosts.

### Performance benchmarks

Results from the latest `sync` GitHub Actions benchmark run ([`53230019420`](https://github.com/filispeen/discord.lua/actions/runs/53230019420), commit `593757e`) on a single shared `AMD EPYC 9V45` VM (4 cores, aligned 1,000-message cache, identical deterministic API v10 fixtures across all three runtimes):

| Metric | `discord.lua` (LuaJIT) | `discord.js` (Node 22) | `discord.py` (Python 3.12) | `discord.lua` advantage |
| :--- | ---: | ---: | ---: | :--- |
| Cold start | **14.97 ms** | 215.78 ms | 187.38 ms | **12.5×** faster than py / **14.4×** vs js |
| Baseline RSS | **8.29 MB** | 94.72 MB | 44.64 MB | **5.4×** less RAM than py / **11.4×** vs js |
| Guild hydration (5 guilds, 1k members) | **9.70 ms** | 45.12 ms | 2,011.9 ms | **4.65×** faster than js / **207×** vs py |
| Cache lookups | **138.04M ops/s** | 14.94M ops/s | 18.76M ops/s | **7.36×** faster than py / **9.24×** vs js |
| Gateway burst (5,000 `MESSAGE_CREATE`) | **100,386 ev/s** (`49.81 ms`) | 52,915 ev/s (`94.49 ms`) | 41,765 ev/s (`119.72 ms`) | **1.90×** faster than js / **2.40×** vs py |
| Gateway peak RSS | **21.33 MB** | 129.96 MB | 52.28 MB | **2.45×** less RAM than py / **6.09×** vs js |
| Embed build + JSON | **225,131 ops/s** | 11,172 ops/s | 109,896 ops/s | **2.05×** faster than py / **20.2×** vs js |
| UI View/Components + JSON | **141,553 ops/s** | 60,092 ops/s | 35,324 ops/s | **2.36×** faster than js / **4.01×** vs py |
| Message JSON → model | **280,356 ops/s** | 192,685 ops/s | 85,732 ops/s | **1.45×** faster than js / **3.27×** vs py |
| Prefix command dispatch | **3.80M ops/s** | 3.55M ops/s* | 59.5k ops/s | **1.07×** faster than js / **63.8×** vs py |
| REST 429 retry recovery (`50 ms` `Retry-After`) | **54.16 ms** | 161.29 ms | **50.97 ms** | **2.98×** faster than js (~3 ms behind py) |

> [!NOTE]
> `*` `discord.js` v14 does not ship a built-in prefix command router, so the benchmark uses a manual `Collection` lookup router for `discord.js`.
>
> On mock REST throughput, both `discord.lua` (`50.60` seq / `50.00` conc req/s) and `discord.js` (`49.50` / `47.60` req/s) proactively enforce Discord's **50 req/s global rate limit** client-side, whereas `discord.py` (`5,973.7` seq / `8,868.2` conc req/s) throttles reactively on HTTP `429`. Full methodology and reproduction instructions are in [`benchmarks/README.md`](benchmarks/README.md) (Ukrainian).

## Features

### Capabilities overview

| Area | What's included | Docs |
| :--- | :--- | :--- |
| Gateway & Caching | WebSocket v10, automatic sharding, O(1) bounded FIFO/LRU stores for messages, channels, members, roles, and voice states | [`docs/guides/sharding.md`](docs/guides/sharding.md) |
| Commands & Routing | Prefix commands, slash commands, subcommand groups, user/message context menus, autocomplete, hybrid prefix + slash | [`docs/guides/slash-commands.md`](docs/guides/slash-commands.md) |
| UI & Interactions | Buttons, all select types, Views with timeouts, Modals, Discord Components V2, wildcard `custom_id` routing | [`docs/guides/components-and-views.md`](docs/guides/components-and-views.md) |
| Bot Architecture | Declarative `discord.cog`, hot-reloadable extensions, checks, cooldowns, background tasks, `wait_for` | [`docs/guides/extensions-cogs-and-tasks.md`](docs/guides/extensions-cogs-and-tasks.md) |
| Discord API v10 Models | Embeds, attachments, AutoMod, Scheduled Events, Polls, Monetization, Soundboard, Application Emojis | [`docs/api/additional-models.md`](docs/api/additional-models.md) |
| Voice & Audio | Playback and recording sinks, Opus, libsodium, DAVE E2EE, optional verified native bundle | [`docs/guides/voice.md`](docs/guides/voice.md) |

### Performance optimizations (built-in)

- **O(1) bounded cache stores:** Two-level guild/channel maps with intrusive doubly-linked O(1) FIFO queues and zero composite string keys for messages, members, and roles, FIFO eviction for channels, and O(1) LRU eviction for voice states ([`lib/cache/`](lib/cache/)).
- **LuaJIT-optimized JSON codec:** Optional `string.buffer` fast paths, `json.null` identity preservation, and Luvit `json`/`dkjson` compatibility (decoded `{}` does not retain `__jsontype`) ([`lib/core/fast_json.lua`](lib/core/fast_json.lua)).
- **Pooled coroutine dispatch:** Bounded coroutine pooling, copy-on-write listener arrays, and synchronous internal `Shard → ShardManager → Client → Bot` forwarding that skips redundant coroutine hops ([`lib/core/event_dispatch.lua`](lib/core/event_dispatch.lua), [`lib/gateway/`](lib/gateway/)).
- **Low-latency HTTP transport:** Keep-alive `TCP_NODELAY` single-write HTTP/1.1 transport with DNS caching and proactive per-route + global rate limiting ([`lib/http/transport.lua`](lib/http/transport.lua), [`lib/http/ratelimiter.lua`](lib/http/ratelimiter.lua)).
- **Low-allocation models, UI, and routing:** Shared class metatables, register-only 5-row layout scanning in `View`, pure-integer ISO-8601 parsing, and byte-scanned prefix command dispatch ([`lib/models/`](lib/models/), [`lib/ui/`](lib/ui/), [`lib/commands/bot.lua`](lib/commands/bot.lua)).

## Feature comparison

✅ Built in · ⚠️ Manual, extra package, or limited support · ❌ No built-in high-level API

| Feature | `discord.lua` | `Discordia` | `discord.js` | `discord.py` |
| :--- | :---: | :---: | :---: | :---: |
| Gateway events | ✅ | ✅ | ✅ | ✅ |
| REST API and Discord models | ✅ | ✅ | ✅ | ✅ |
| Cache-backed models | ✅ | ✅ | ✅ | ✅ |
| Rate-limit handling | ✅ | ✅ | ✅ | ✅ |
| Concurrency model | Coroutines | Coroutines | Promises (`async`/`await`) | `asyncio` (`async`/`await`) |
| Prefix command framework | ✅ | ⚠️ Manual | ⚠️ Manual | ✅ (`ext.commands`) |
| Slash commands | ✅ | ❌ | ✅ | ✅ |
| User and message context commands | ✅ | ❌ | ✅ | ✅ |
| Command groups and subcommands | ✅ | ❌ | ✅ | ✅ |
| Autocomplete | ✅ | ❌ | ✅ | ✅ |
| Application command sync | ✅ | ❌ | ⚠️ Manual REST | ✅ |
| Hybrid prefix + slash commands | ✅ | ❌ | ❌ | ✅ |
| Interaction responses and follow-ups | ✅ | ❌ | ✅ | ✅ |
| Buttons and select menus | ✅ | ❌ | ✅ | ✅ |
| Views and timeouts | ✅ | ❌ | ⚠️ Collectors | ✅ |
| Modals | ✅ | ❌ | ✅ | ✅ |
| Discord Components V2 | ✅ | ❌ | ✅ (14.19+) | ✅ (2.6+) |
| Scheduled events | ✅ | ❌ | ✅ | ✅ |
| AutoMod | ✅ | ❌ | ✅ | ✅ |
| Polls | ✅ | ❌ | ✅ | ✅ |
| Monetization | ✅ | ❌ | ✅ | ✅ |
| Application emojis | ✅ | ❌ | ✅ | ✅ |
| Checks, cooldowns and error handlers | ✅ | ❌ | ❌ | ✅ |
| Extensions, cogs and task helpers | ✅ | ❌ | ❌ | ✅ |
| Voice | ⚠️ Native bundle/libs | ✅ | ⚠️ `@discordjs/voice` | ⚠️ `[voice]` extra |
| Automatic gateway sharding | ✅ | ✅ | ✅ | ✅ |

## Installation

Install with [Lit](https://luvit.io/lit.html):

```bash
lit install filispeen/discord.lua
```

> [!NOTE]
> For voice on Linux x64 and Windows x64, set `DISCORD_LUA_AUTO_INSTALL=1` before the first `require("discord.lua")` (or run `install.lua`) to download and verify the native voice bundle (`libsodium`, `libopus`, `libdave`, `ffmpeg`, `ffprobe`, plus `libssp-0.dll` on Windows). See the [installation guide](docs/getting-started/installation.md) for platform requirements and manual/system library setup.

> [!TIP]
> Prefix commands require the `MESSAGE_CONTENT` privileged intent both in your bot code and in the Discord Developer Portal. See [configuration](docs/getting-started/configuration.md) for details.

## Quick start

### Prefix bot

```lua
local discord = require("discord.lua")

local bot = discord.Bot({
    intents = { "GUILDS", "GUILD_MESSAGES", "MESSAGE_CONTENT" },
})

bot:on("ready", function()
    print("Bot is ready!")
end)

bot:command("ping", function(msg)
    msg:reply("Pong!")
end)

bot:run(assert(os.getenv("DISCORD_TOKEN"), "DISCORD_TOKEN is required"))
```

### Slash interactions bot

```lua
local discord = require("discord.lua")

local bot = discord.Bot()

bot:on("ready", function()
    print("Bot is ready!")
end)

bot:slash_command("ping", {
    description = "Repeats back pong",
    callback = function(ctx)
        ctx:respond("Pong!")
    end,
})

bot:slash_command("roll", {
    description = "Rolls a die",
    options = {
        {
            name = "sides",
            type = discord.enums.OPTION_TYPE.INTEGER,
            description = "Number of sides, defaults to 6",
            required = false,
        },
    },
    callback = function(ctx)
        local sides = ctx:get_arg("sides", 6)
        ctx:respond("Rolled: " .. math.random(1, sides))
    end,
})

bot:run(assert(os.getenv("DISCORD_TOKEN"), "DISCORD_TOKEN is required"))
```

### Declarative cog bot

```lua
local discord = require("discord.lua")
local opt = discord.option

local bot = discord.Bot({ intents = { "GUILDS" }, prefix = "!" })

bot:add_cog(discord.cog("Tools", {
    slash = {
        roll = {
            description = "Rolls a die",
            options = { opt.int("sides", "Number of sides", { min = 2, max = 100 }) },
            run = function(self, ctx)
                local sides = ctx:get_arg("sides", 6)
                ctx:reply("Rolled: " .. math.random(1, sides))
            end,
        },
    },
}))

bot:run(assert(os.getenv("DISCORD_TOKEN"), "DISCORD_TOKEN is required"))
```

<details>
<summary>All examples in <code>examples/</code></summary>

- [`examples/basic_bot.lua`](examples/basic_bot.lua) — Minimal bot with a `ping` prefix command
- [`examples/on_message.lua`](examples/on_message.lua) — Listening to the `message_create` event
- [`examples/interaction_bot.lua`](examples/interaction_bot.lua) — Slash commands and interactions
- [`examples/cog_bot.lua`](examples/cog_bot.lua) — Modular bot with declarative cogs, `discord.option`, and wildcard component handlers
- [`examples/view_button.lua`](examples/view_button.lua) — Interactive button with a `View` timeout
- [`examples/hybrid_command.lua`](examples/hybrid_command.lua) — Hybrid command (prefix and slash)
- [`examples/voice_play.lua`](examples/voice_play.lua) — Playing audio with the voice client
- [`examples/voice_record.lua`](examples/voice_record.lua) — Recording voice audio to sinks
- [`examples/sharded_bot.lua`](examples/sharded_bot.lua) — Auto-sharded gateway setup

</details>

## Architecture

Incoming Gateway WebSocket frames flow synchronously from `Shard` through `ShardManager` into `Client` (updating O(1) bounded FIFO/LRU cache stores) and then `Bot`, which dispatches prefix commands, interactions, and user event listeners on bounded pooled coroutines so handlers can yield for HTTP calls without blocking the read loop. Outbound REST calls share a keep-alive `TCP_NODELAY` transport coordinated by per-route and global rate-limit buckets.

<details>
<summary>Pipeline diagram and subsystem map</summary>

```mermaid
flowchart TD
    GW["Discord Gateway (WebSocket v10)"] --> Shard["Shard & JSON Decode (fast_json)"]
    Shard --> Mgr["ShardManager (auto-sharding)"]
    Mgr --> Client["Client (models & O(1) FIFO/LRU cache)"]
    Client --> Bot["Bot (prefix, cog, slash & component routers)"]
    Client -- "User listeners" --> Pool["Pooled Coroutine Dispatcher (event_dispatch)"]
    Bot -- "Async handlers & commands" --> Pool
    Pool --> REST["HttpClient & RateLimiter (keep-alive TCP_NODELAY)"]
    REST --> API["Discord REST API v10"]
    Client --> Voice["VoiceClient (Opus, libsodium & DAVE E2EE)"]
```

| Subsystem | Role | Source |
| :--- | :--- | :--- |
| Gateway | WebSocket v10 shard lifecycle, heartbeats, resume, and multi-shard orchestration | [`lib/gateway/`](lib/gateway/) |
| Cache | O(1) bounded FIFO/LRU stores for messages, channels, members, roles, and voice states | [`lib/cache/`](lib/cache/) |
| HTTP & Rate Limits | Keep-alive `TCP_NODELAY` transport, DNS cache, proactive per-route & global buckets, `429` recovery | [`lib/http/`](lib/http/) |
| Core Runtime | `fast_json`, `event_dispatch` coroutine pool, copy-on-write emitter, class system, enums | [`lib/core/`](lib/core/) |
| Models | Low-allocation Discord API models (`Message`, `Embed`, `User`, `Guild`, `Colour`, flags) | [`lib/models/`](lib/models/) |
| UI & Components | `View`, `Button`, `Select`, `Modal`, and Components V2 builders | [`lib/ui/`](lib/ui/) |
| Commands & Interactions | `Bot`, declarative `Cog`, checks, cooldowns, tasks, slash/context/autocomplete trees | [`lib/commands/`](lib/commands/), [`lib/interactions/`](lib/interactions/) |
| Voice | Voice Gateway, UDP transport, Opus, libsodium, DAVE E2EE, sources and recording sinks | [`lib/voice/`](lib/voice/) |

</details>

## Development, testing, and benchmarks

Install dependencies with Lit, then run linting, tests, or the cross-library benchmark suite from the repository root:

```bash
# Install Luvit dependencies
lit install

# Lint with luacheck
luacheck --no-unused-args .

# Run the busted test suite under Luvit
LUA_PATH="./spec/?.lua;./deps/?.lua;./deps/?/init.lua;${LUA_PATH:-}" \
  luvit spec/busted_runner.lua -p _spec.lua -r spec

# Run benchmarks (see benchmarks/README.md for discord.py / discord.js setup)
python3 benchmarks/run.py --targets lua --suites startup,gateway,micro
```

## Documentation

Full documentation is published at **[filispeen.github.io/discord.lua](https://filispeen.github.io/discord.lua/)**.

- [`docs/getting-started/installation.md`](docs/getting-started/installation.md): Runtime setup and native voice bundle requirements.
- [`docs/getting-started/first-bot.md`](docs/getting-started/first-bot.md): Step-by-step first bot walkthrough.
- [`docs/guides/slash-commands.md`](docs/guides/slash-commands.md): Slash commands, options, and syncing.
- [`docs/guides/components-and-views.md`](docs/guides/components-and-views.md): Buttons, selects, Views, and Components V2.
- [`docs/guides/extensions-cogs-and-tasks.md`](docs/guides/extensions-cogs-and-tasks.md): Declarative cogs, hot reload, and background tasks.
- [`docs/guides/voice.md`](docs/guides/voice.md): Voice playback and recording.
- [`docs/api/bot.md`](docs/api/bot.md): `Bot` API reference.
- [`benchmarks/README.md`](benchmarks/README.md) (Ukrainian): Benchmark methodology, mock server architecture, and reproduction guide.

## Star history

[![Star History Chart](https://api.star-history.com/chart?repos=filispeen/discord.lua&type=date&legend=top-left)](https://www.star-history.com/?repos=filispeen%2Fdiscord.lua&type=date&releases=&legend=top-left)

## Reference and acknowledgments

- [Pycord](https://github.com/Pycord-Development/pycord/) — API design inspiration for high-level commands, Views, and cogs.
- [Luvit](https://luvit.io/) and [LuaJIT](https://luajit.org/) — asynchronous runtime and JIT compiler powering `discord.lua`.
