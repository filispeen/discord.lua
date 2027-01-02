# Voice API

## `VoiceClient`

Instances are returned by `Channel:connect(client)`.

### State

`is_connected()`, `is_playing()`, and `is_paused()` return the corresponding current state booleans. `elapsed()` returns the tracked elapsed playback value.

### `voice:connect()` / `voice:disconnect([force])`

`connect` sends the gateway voice-state update and returns `true`. `disconnect` stops playback/jitter/keepalive timers, closes socket resources, resets state, sends a leave voice-state update, and returns `true`. With `force` falsy, it also calls `self:stop()` when playing and closes the timer handles; with `force` truthy, it skips `self:stop()` and `timer:close()`.

### `voice:move_to(channel)`

Moves to a different voice channel through the client gateway. Raises `"Not connected"` if `voice` is not currently connected.

### `voice:play(source[, options])`

Starts a source when the voice client is connected. Returns `true` on start or `false, "Not connected"`.

### `voice:play_ffmpeg(source[, opts])`

Creates `FFmpegAudioSource` and starts it. `opts` accepts `before_options`, `options`, `loglevel`, `pipe`, `prebuffer_frames`, and `executable`. Returns `true, source_object` or `false, error_message`.

### `voice:set_volume(volume)`

Changes an active PCM source volume. Returns `true`, or `false, reason`; it rejects negative values, inactive playback, and Opus passthrough.

### `voice:stop()` / `voice:pause()` / `voice:resume()`

Control playback and return `true`. `stop` also cleans up the active source.

### `voice:send_audio_packet(data, encode)`

Encodes PCM to Opus when `encode` is truthy, encrypts with DAVE when the session is ready, and sends the packet over UDP. Returns `true`, or `false, reason`.

### `voice:start_recording(sink, finished_callback, ...)`

Starts receiving audio into `sink` and stores extra callback arguments. See [Voice](../guides/voice.md#recording) for required connection timing.

### `voice:stop_recording()`

Finalizes the active sink and invokes its completion callback. Returns `true`, or `false, "Not recording"`.

## Sources and sinks

`AudioSource` is the base interface with `read`, `is_playing`, `is_opus`, and `cleanup`. Built-in sources under `discord.lua/lib/voice/sources/` are `PCMSource` (`pcm_source`), `PCMVolumeTransformer` (`pcm_volume_transformer`), `FFmpegAudioSource` (`ffmpeg_audio_source`), and `FFmpegOpusSource` (`ffmpeg_opus_source`).

`Sink` provides `get_all_audio()` and `get_user_audio(user_id)`. Built-in sinks under `discord.lua/lib/voice/sinks/` include `WaveSink` (`wave_sink`), `PCMSink` (`pcm_sink`), and `OpusSink` (`opus_sink`). `WaveSink:cleanup()` concatenates per-user PCM into a WAV binary string; `PCMSink` inherits the no-op `cleanup()`, leaving `audio_data[user_id].file` as an array of chunks. `OpusSink` sets `wants_raw_opus = true` and is the base for `MP3Sink`, `OGGSink`, `MKASink`, `MKVSink`, `MP4Sink`, and `M4ASink`, which are unmuxed stubs that concatenate raw Opus RTP payloads without writing valid container headers.

`FFmpegOpusSource` is passthrough-oriented and exposes `probe`/`from_probe`; its output cannot be volume-adjusted by `VoiceClient:set_volume`.
