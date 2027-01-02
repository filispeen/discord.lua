# Installation

`discord.lua` targets [Luvit](https://luvit.io/) and Lit. Install the package in your bot project:

```sh
lit install filispeen/discord.lua
```

Then load it by package name:

```lua
local discord = require("discord.lua")
```

The library creates WebSocket and HTTP clients through Luvit dependencies. Voice playback, recording, encryption, and DAVE additionally use FFmpeg, Opus, libsodium, and libdave; see [Voice limitations](../guides/voice.md#limitations-and-native-dependencies).

## Native voice bundle

The Lit package does not include native binaries (`package.lua` ships only license files, `COPYING`, and `bundle.sha256`).

By default, `require("discord.lua")` does not download anything. On Linux x64 and Windows x64, set `DISCORD_LUA_AUTO_INSTALL=1` before the first `require("discord.lua")`, or run `luvit install.lua` directly, to download the release asset matching `package.lua`'s version into `lib/bundle/`:

- Linux x64 (`discord-bundle-linux-x64.tar.xz`): `linux-x64/bin/ffmpeg`, `linux-x64/bin/ffprobe`, `linux-x64/lib/libsodium.so`, `linux-x64/lib/libopus.so`, and `linux-x64/lib/libdave.so`.
- Windows x64 (`discord-bundle-windows-x64.zip`): `windows-x64/bin/ffmpeg.exe`, `windows-x64/bin/ffprobe.exe`, `windows-x64/dll/libopus-0.x64.dll`, `windows-x64/dll/libsodium-x64.dll`, `windows-x64/dll/libdave-x64.dll`, and `windows-x64/dll/libssp-0.dll`.

Auto-install only runs when `DISCORD_LUA_AUTO_INSTALL=1` and at least one required file for the platform is missing. If installation fails during `require("discord.lua")`, the library logs `discord.lua: native bundle unavailable: ...` to `stderr` and continues loading. Set `BUNDLE_INSTALL_DRY_RUN=1` when running `install.lua` to print the release asset URL without downloading.

`install.lua` downloads the archive through Luvit's `coro-http` module, verifies its SHA-256 checksum against `bundle.sha256` (aborting extraction on a mismatch), and extracts it into `lib/bundle/`:

- On Linux, verification uses `sha256sum` and extraction uses `tar -xJf`.
- On Windows, verification uses PowerShell's `Get-FileHash -Algorithm SHA256` and extraction uses `Expand-Archive`.

Only Linux x64 and Windows x64 have automatic bundles. On other platforms, install compatible FFmpeg, Opus, libsodium, and libdave libraries through your system and make them available on `PATH` or to the dynamic loader.

## Repository checkout

When running directly from a checkout, configure Luvit's module path so `require("discord.lua")` resolves to this package. The repository's `init.lua` is its entry point.

In a raw checkout, `package.lua` sets `version = "REPLACE_ME"` (and `bundle.sha256` holds `REPLACE_ME` placeholders), so `install.lua` prints a skip message and does not download a bundle. Install native dependencies manually or use a tagged release package.

If a local `pycord/` directory exists in your checkout, do not depend on it; it is gitignored as a reference copy and is not part of the Lua runtime package.
