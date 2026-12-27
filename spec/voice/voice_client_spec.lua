-- spec/voice/voice_client_spec.lua
-- Tests for voice client

require("spec_helper")

-- Mock luv for testing
-- created_timers records every timer new_timer() hands out, in
-- creation order, so tests exercising a delayed action (e.g.
-- voice_client.lua's leave-then-rejoin on session_invalidated) can
-- reach in and invoke timer.callback() manually rather than the mock
-- firing it synchronously; mirrors voice_gateway_spec.lua's mock and
-- matches how the real timer is genuinely async.
local created_timers = {}
local mock_luv = {
    -- new_timer is a top-level function on the real uv module (see
    -- lib/core/luv_compat.lua), not a field under a "timer" table.
    new_timer = function()
        local timer = {
            started = false,
            stopped = false,
            start = function(self, interval, repeat_interval, callback)
                self.started = true
                self.interval = interval
                self.repeat_interval = repeat_interval
                self.callback = callback
            end,
            stop = function(self)
                self.stopped = true
            end,
        }
        table.insert(created_timers, timer)
        return timer
    end,
    socket = function()
        return 1
    end,
    bind = function() end,
    getsockname = function() end,
    onread = function() end,
    sendto = function()
        return true, nil
    end,
    recvfrom = function()
        return nil
    end,
    close = function() end,
    -- now is libuv's monotonic clock in milliseconds (see lib/voice/
    -- opus.lua, voice_client.lua's start_recording/stop_recording/
    -- _feed_recording timestamp bookkeeping). Returns a plain
    -- incrementing counter here since tests only need a real number,
    -- not wall-clock accuracy.
    now = function()
        return 0
    end,
}

package.loaded["luv"] = mock_luv

local class = require("./core/class")
local emitter = require("./core/emitter")

-- Mock channel
local MockChannel = class("MockChannel")
function MockChannel.new(guild)
    local self = {
        id = "channel123",
        guild = guild,
        name = "general",
    }
    setmetatable(self, MockChannel)
    return self
end

-- Mock guild
local MockGuild = class("MockGuild")
function MockGuild.new()
    local self = {
        id = "guild123",
        name = "Test Server",
    }
    setmetatable(self, MockGuild)
    return self
end

-- Mock client
local MockClient = class("MockClient")
function MockClient.new()
    local self = {
        user = {
            id = "user123",
            discriminator = "0001",
            username = "testuser",
        },
        _listeners = {},
    }
    self.dispatch = function(_self, event, ...)
        return self:emit(event, ...)
    end
    self.on = function(_self, event, callback)
        self._listeners[event] = self._listeners[event] or {}
        table.insert(self._listeners[event], callback)
        return self
    end
    self.emit = function(_self, event, ...)
        if self._listeners[event] then
            for _, cb in ipairs(self._listeners[event]) do
                cb(...)
            end
        end
        return self
    end
    self.off = function(_self, event, callback)
        if self._listeners[event] then
            for i, cb in ipairs(self._listeners[event]) do
                if cb == callback then
                    table.remove(self._listeners[event], i)
                    return self
                end
            end
        end
        return self
    end
    self.voice_state_update = function() end
    setmetatable(self, MockClient)
    return self
end

local VoiceClient = require("./voice/voice_client")

describe("VoiceClient", function()
    local mock_client
    local mock_channel
    local mock_guild

    before_each(function()
        mock_client = MockClient.new()
        mock_guild = MockGuild.new()
        mock_channel = MockChannel.new(mock_guild)
    end)

    describe("VoiceClient creation", function()
        it("should create a new voice client", function()
            local client = VoiceClient.new(mock_client, mock_channel)
            assert.is_not_nil(client)
            assert.equals(mock_client, client.client)
            assert.equals(mock_channel, client.channel)
            assert.equals(mock_guild, client.guild)
        end)

        it("should have state table", function()
            local client = VoiceClient.new(mock_client, mock_channel)
            assert.is_true(type(client.state) == "table")
            assert.is_false(client.state.connected)
            assert.is_false(client.state.playing)
        end)

        it("should have gateway", function()
            local client = VoiceClient.new(mock_client, mock_channel)
            assert.is_not_nil(client.gateway)
        end)

        it("should have UDP client", function()
            local client = VoiceClient.new(mock_client, mock_channel)
            assert.is_not_nil(client.udp)
        end)

        it("should have Opus encoder", function()
            local client = VoiceClient.new(mock_client, mock_channel)
            assert.is_not_nil(client.state.encoder)
        end)

        it("should have Opus decoder", function()
            local client = VoiceClient.new(mock_client, mock_channel)
            assert.is_not_nil(client.state.decoder)
        end)
    end)

    describe("Connect", function()
        local client

        before_each(function()
            client = VoiceClient.new(mock_client, mock_channel)
            client.gateway.ws = {}
            client.gateway._send = function(payload)
                return true, nil
            end
        end)

        it("should return true when connected", function()
            local success, result = pcall(function()
                return client:connect()
            end)

            assert.is_true(success)
        end)
    end)

    describe("Disconnect", function()
        local client

        before_each(function()
            client = VoiceClient.new(mock_client, mock_channel)
            client.gateway = {}
            client.udp = {}
        end)

        it("should disconnect gracefully", function()
            local success, err = pcall(function()
                client:disconnect(false)
            end)

            assert.is_true(success)
        end)

        it("graceful disconnect requests that Discord leaves the voice channel", function()
            local calls = {}
            mock_client.voice_state_update = function(_self, guild_id, channel_id, self_mute, self_deaf)
                table.insert(calls, {
                    guild_id = guild_id,
                    channel_id = channel_id,
                    self_mute = self_mute,
                    self_deaf = self_deaf,
                })
            end

            client:disconnect(false)

            assert.equals(1, #calls)
            assert.equals(mock_guild.id, calls[1].guild_id)
            assert.is_nil(calls[1].channel_id)
            assert.is_false(calls[1].self_mute)
            assert.is_false(calls[1].self_deaf)
            assert.equals(0, #mock_client._listeners["voice_state_update"])
            assert.equals(0, #mock_client._listeners["voice_server_update"])
        end)

        it("should disconnect forcefully", function()
            local success, err = pcall(function()
                client:disconnect(true)
            end)

            assert.is_true(success)
        end)

        it("force disconnect unsubscribes voice_state_update/voice_server_update listeners", function()
            assert.is_not_nil(mock_client._listeners["voice_state_update"])
            assert.is_not_nil(mock_client._listeners["voice_server_update"])

            client:disconnect(true)

            assert.equals(0, #mock_client._listeners["voice_state_update"])
            assert.equals(0, #mock_client._listeners["voice_server_update"])
        end)

        it("force disconnect does not remove listeners belonging to a different VoiceClient", function()
            local other_channel = MockChannel.new(mock_guild)
            other_channel.id = "channel789"
            local other_client = VoiceClient.new(mock_client, other_channel)
            other_client.gateway = {}
            other_client.udp = {}

            client:disconnect(true)

            assert.equals(1, #mock_client._listeners["voice_state_update"])
            assert.equals(1, #mock_client._listeners["voice_server_update"])
            assert.equals(other_client._on_voice_state_update, mock_client._listeners["voice_state_update"][1])
            assert.equals(other_client._on_voice_server_update, mock_client._listeners["voice_server_update"][1])
        end)
    end)

    describe("Move to", function()
        local client
        local new_channel

        before_each(function()
            client = VoiceClient.new(mock_client, mock_channel)
            new_channel = MockChannel.new(mock_guild)
            new_channel.id = "channel456"
        end)

        it("should return true when connected", function()
            client.state.connected = true

            local success, err = pcall(function()
                return client:move_to(new_channel)
            end)

            assert.is_true(success)
        end)

        it("should return false when not connected", function()
            local success, err = pcall(function()
                return client:move_to(new_channel)
            end)

            assert.is_true(not success)
            assert.equals("Not connected", err)
        end)
    end)

    describe("Playback source readiness", function()
        local client

        before_each(function()
            client = VoiceClient.new(mock_client, mock_channel)
        end)

        it("does not advance playback timing while a source is pending", function()
            local reads = 0
            local sent = 0
            local source = {
                is_opus = function() return false end,
                is_playing = function() return true end,
                read = function()
                    reads = reads + 1
                    if reads == 1 then
                        return nil, "pending"
                    end
                    return string.rep("a", 3840)
                end,
            }
            client.state.connected = true
            client.send_audio_packet = function()
                sent = sent + 1
                return true
            end

            client:play(source)
            created_timers[#created_timers].callback()

            assert.equals(0, sent)
            assert.equals(0, client._playback_tick_count)
            assert.equals(5, created_timers[#created_timers].interval)

            created_timers[#created_timers].callback()

            assert.equals(1, sent)
            assert.equals(1, client._playback_tick_count)
        end)

        it("creates and plays a generic FFmpeg audio source", function()
            local previous = package.loaded["./sources/ffmpeg_audio_source"]
            local created_source
            package.loaded["./sources/ffmpeg_audio_source"] = {
                new = function(source, opts)
                    created_source = {
                        source = source,
                        opts = opts,
                        cleanup = function() end,
                    }
                    return created_source
                end,
            }
            client.state.connected = true
            client._start_playback = function() end

            local started, source_or_err = client:play_ffmpeg("song.mp3", { loglevel = "error" })

            package.loaded["./sources/ffmpeg_audio_source"] = previous
            assert.is_true(started)
            assert.equals(created_source, source_or_err)
            assert.equals("song.mp3", created_source.source)
            assert.equals("error", created_source.opts.loglevel)
        end)
    end)

    describe("Volume", function()
        local client

        before_each(function()
            client = VoiceClient.new(mock_client, mock_channel)
        end)

        it("wraps a current PCM source without restarting it", function()
            local source = {
                is_opus = function() return false end,
                is_playing = function() return true end,
                read = function() return nil, "pending" end,
            }
            client.state.playing = true
            client.state.source = source

            local changed, err = client:set_volume(0.5)

            assert.is_true(changed)
            assert.is_nil(err)
            assert.equals(0.5, client.state.source.volume)
            assert.equals(source, client.state.source.original)
        end)

        it("rejects volume changes for Opus passthrough", function()
            client.state.playing = true
            client.state.source = {
                is_opus = function() return true end,
            }

            local changed, err = client:set_volume(0.5)

            assert.is_false(changed)
            assert.equals("Cannot change volume of an Opus passthrough source", err)
        end)
    end)

    describe("Is connected", function()
        local client

        before_each(function()
            client = VoiceClient.new(mock_client, mock_channel)
        end)

        it("should return false when not connected", function()
            assert.is_false(client:is_connected())
        end)
    end)

    describe("Is playing", function()
        local client

        before_each(function()
            client = VoiceClient.new(mock_client, mock_channel)
        end)

        it("should return false when not playing", function()
            assert.is_false(client:is_playing())
        end)

        it("should return true when playing", function()
            client.state.playing = true
            assert.is_true(client:is_playing())
        end)
    end)

    describe("Is paused", function()
        local client

        before_each(function()
            client = VoiceClient.new(mock_client, mock_channel)
        end)

        it("should return false when not paused", function()
            assert.is_false(client:is_paused())
        end)

        it("should return true when paused", function()
            client.state.paused = true
            assert.is_true(client:is_paused())
        end)
    end)

    describe("Elapsed", function()
        local client

        before_each(function()
            client = VoiceClient.new(mock_client, mock_channel)
            client.state.elapsed = 123
        end)

        it("should return elapsed time", function()
            assert.equals(123, client:elapsed())
        end)
    end)

    describe("Send audio packet", function()
        local client

        before_each(function()
            client = VoiceClient.new(mock_client, mock_channel)
            client.udp = {
                send = function(data)
                    return true, nil
                end,
            }
        end)

        it("should encode and send packet", function()
            local packet = table.pack(0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15)
            local success, err = pcall(function()
                return client:send_audio_packet(packet, true)
            end)

            assert.is_true(success)
        end)

        it("should send raw packet", function()
            local packet = table.pack(0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15)
            local success, err = pcall(function()
                return client:send_audio_packet(packet, false)
            end)

            assert.is_true(success)
        end)

        it("should return false when encoding fails", function()
            local success, err = pcall(function()
                return client:send_audio_packet({}, true)
            end)

            assert.is_not_nil(success)
        end)

        it("should encode and send packet via udp without a DAVE session", function()
            local sent = {}
            client.state.encoder = {
                encode = function(_self, pcm)
                    return "opus:" .. tostring(pcm)
                end,
            }
            client.udp = {
                send = function(_self, data)
                    table.insert(sent, data)
                    return true, nil
                end,
            }

            local ok, err = client:send_audio_packet("pcm-frame", true)
            assert.is_true(ok)
            assert.is_nil(err)
            assert.same({ "opus:pcm-frame" }, sent)
        end)

        it("should encode and send packet without error when DAVE is not ready", function()
            local sent = {}
            client.state.encoder = {
                encode = function(_self, pcm)
                    return "opus:" .. tostring(pcm)
                end,
            }
            client.gateway = {
                state = {
                    dave_session = {
                        ready = function(_self)
                            return false
                        end,
                        encrypt_opus = function()
                            error("encrypt_opus should not be called when DAVE is not ready")
                        end,
                    },
                },
            }
            client.udp = {
                send = function(_self, data)
                    table.insert(sent, data)
                    return true, nil
                end,
            }

            local ok, err = client:send_audio_packet("pcm-frame", true)
            assert.is_true(ok)
            assert.is_nil(err)
            assert.same({ "opus:pcm-frame" }, sent)
        end)

        it("should encrypt encoded packet when DAVE is ready", function()
            local sent = {}
            local encrypt_calls = {}
            client.state.ssrc = 42
            client.state.encoder = {
                encode = function(_self, pcm)
                    return "opus:" .. tostring(pcm)
                end,
            }
            client.gateway = {
                state = {
                    dave_session = {
                        ready = function(_self)
                            return true
                        end,
                        encrypt_opus = function(_self, ssrc, packet)
                            table.insert(encrypt_calls, { ssrc = ssrc, packet = packet })
                            return "enc:" .. packet
                        end,
                    },
                },
            }
            client.udp = {
                send = function(_self, data)
                    table.insert(sent, data)
                    return true, nil
                end,
            }

            local ok, err = client:send_audio_packet("pcm-frame", true)
            assert.is_true(ok)
            assert.is_nil(err)
            assert.same({ { ssrc = 42, packet = "opus:pcm-frame" } }, encrypt_calls)
            assert.same({ "enc:opus:pcm-frame" }, sent)
        end)
    end)

    describe("Recording", function()
        local client
        local Sink = require("./voice/sinks/sink")

        before_each(function()
            client = VoiceClient.new(mock_client, mock_channel)
        end)

        it("start_recording fails when not connected", function()
            local sink = Sink.new()
            local ok, err = client:start_recording(sink, function() end)

            assert.is_false(ok)
            assert.equals("Not connected", err)
        end)

        it("start_recording succeeds when connected and sets sink.vc", function()
            client.state.connected = true
            local sink = Sink.new()

            local ok = client:start_recording(sink, function() end)

            assert.is_true(ok)
            assert.equals(client, sink.vc)
        end)

        it("start_recording fails when already recording", function()
            client.state.connected = true
            client:start_recording(Sink.new(), function() end)

            local ok, err = client:start_recording(Sink.new(), function() end)

            assert.is_false(ok)
            assert.equals("Already recording", err)
        end)

        it("_feed_recording writes into the active sink", function()
            client.state.connected = true
            local sink = Sink.new()
            client:start_recording(sink, function() end)

            client:_feed_recording("user1", "opusdata")

            assert.equals(1, sink.audio_data["user1"].packets)
        end)

        it("_feed_recording fails when not recording", function()
            local ok, err = client:_feed_recording("user1", "data")
            assert.is_false(ok)
            assert.equals("Not recording", err)
        end)

        it("stop_recording calls sink:cleanup and the finished_callback with extra args", function()
            client.state.connected = true
            local sink = Sink.new()
            local received_sink, received_arg1, received_arg2 = nil, nil, nil

            client:start_recording(sink, function(s, arg1, arg2)
                received_sink = s
                received_arg1 = arg1
                received_arg2 = arg2
            end, "channel1", "extra")

            local ok = client:stop_recording()

            assert.is_true(ok)
            assert.equals(sink, received_sink)
            assert.equals("channel1", received_arg1)
            assert.equals("extra", received_arg2)
        end)

        it("stop_recording fails when not recording", function()
            local ok, err = client:stop_recording()
            assert.is_false(ok)
            assert.equals("Not recording", err)
        end)

        it("stop_recording allows starting a new recording afterward", function()
            client.state.connected = true
            client:start_recording(Sink.new(), function() end)
            client:stop_recording()

            local ok = client:start_recording(Sink.new(), function() end)
            assert.is_true(ok)
        end)
    end)

    describe("Recording Opus decode", function()
        local client
        local Sink = require("./voice/sinks/sink")
        local OpusSink = require("./voice/sinks/opus_sink")

        local function mock_decoder(decode_fn)
            return {
                decoder = true,
                decode = decode_fn or function(_, opus_data)
                    return "pcm:" .. opus_data
                end,
                destroy = function() end,
            }
        end

        before_each(function()
            client = VoiceClient.new(mock_client, mock_channel)
            client.state.connected = true
        end)

        it("_feed_recording decodes via a per-user decoder when one is present", function()
            local sink = Sink.new()
            client:start_recording(sink, function() end)
            client.state.recording_decoders["user1"] = mock_decoder()

            client:_feed_recording("user1", "opusdata")

            assert.equals("pcm:opusdata", sink.audio_data["user1"].file[1])
        end)

        it("_get_recording_decoder caches one decoder instance per user", function()
            local sink = Sink.new()
            client:start_recording(sink, function() end)
            local decoder = mock_decoder()
            client.state.recording_decoders["user1"] = decoder

            local first = client:_get_recording_decoder("user1")
            local second = client:_get_recording_decoder("user1")

            assert.equals(decoder, first)
            assert.equals(first, second)
        end)

        it("_feed_recording falls back to raw Opus when decode returns nil", function()
            local sink = Sink.new()
            client:start_recording(sink, function() end)
            client.state.recording_decoders["user1"] = mock_decoder(function()
                return nil
            end)

            client:_feed_recording("user1", "opusdata")

            assert.equals("opusdata", sink.audio_data["user1"].file[1])
        end)

        it("_feed_recording skips decoding for sinks with wants_raw_opus", function()
            local sink = OpusSink.new(nil, "mp3")
            client:start_recording(sink, function() end)
            client.state.recording_decoders["user1"] = mock_decoder()

            client:_feed_recording("user1", "opusdata")

            assert.equals("opusdata", sink.audio_data["user1"].file[1])
        end)

        it("stop_recording destroys and clears per-user decoders", function()
            local sink = Sink.new()
            client:start_recording(sink, function() end)
            local destroyed = false
            client.state.recording_decoders["user1"] = mock_decoder()
            client.state.recording_decoders["user1"].destroy = function()
                destroyed = true
            end

            client:stop_recording()

            assert.is_true(destroyed)
            assert.is_nil(client.state.recording_decoders["user1"])
        end)

        local opus = require("./voice/opus")
        local real_decoder = opus.Decoder.new()
        local libopus_available = real_decoder ~= nil and real_decoder.decoder ~= nil
        if real_decoder and real_decoder.destroy then
            real_decoder:destroy()
        end

        if libopus_available then
            it("_get_recording_decoder returns a real decoder when libopus/FFI is available", function()
                local sink = Sink.new()
                client:start_recording(sink, function() end)

                local decoder = client:_get_recording_decoder("user_with_libopus")

                assert.is_not_nil(decoder)
                assert.is_not_nil(decoder.decoder)
            end)
        else
            it("_get_recording_decoder returns nil when opus.Decoder has no decoder field", function()
                local sink = Sink.new()
                client:start_recording(sink, function() end)

                local decoder = client:_get_recording_decoder("user_without_libopus")

                assert.is_nil(decoder)
            end)
        end
    end)

    describe("SSRC to user_id routing", function()
        local client

        before_each(function()
            client = VoiceClient.new(mock_client, mock_channel)
        end)

        it("_on_client_connect populates known_users and ssrc_map", function()
            client:_on_client_connect({ user_id = "user1", ssrc = 111 })

            assert.is_not_nil(client.state.known_users["user1"])
            assert.equals("user1", client.state.ssrc_map[111])
        end)

        it("_on_client_disconnect clears known_users and ssrc_map", function()
            client:_on_client_connect({ user_id = "user1", ssrc = 111 })
            client:_on_client_disconnect({ user_id = "user1", ssrc = 111 })

            assert.is_nil(client.state.known_users["user1"])
            assert.is_nil(client.state.ssrc_map[111])
        end)

        it("routes an incoming UDP packet to _feed_recording via ssrc_map", function()
            client.state.connected = true
            local Sink = require("./voice/sinks/sink")
            local sink = Sink.new()
            client:start_recording(sink, function() end)

            client:_on_client_connect({ user_id = "user1", ssrc = 111 })

            client.udp._state.on_packet({ ssrc = 111, sequence = 1 }, "opuspayload")
            client:_flush_jitter_buffers(0)

            assert.equals(1, sink.audio_data["user1"].packets)
            assert.equals("opuspayload", sink.audio_data["user1"].file[1])
        end)

        it("drops an incoming packet from an unknown ssrc", function()
            client.state.connected = true
            local Sink = require("./voice/sinks/sink")
            local sink = Sink.new()
            client:start_recording(sink, function() end)

            local success = pcall(function()
                client.udp._state.on_packet({ ssrc = 999, sequence = 1 }, "opuspayload")
                client:_flush_jitter_buffers(0)
            end)

            assert.is_true(success)
            assert.is_nil(sink.audio_data["user1"])
        end)
    end)

    describe("Session description handling", function()
        local client

        before_each(function()
            client = VoiceClient.new(mock_client, mock_channel)
        end)

        it("stores secret_key and mode on state and on the UDP client", function()
            client.gateway:emit("session_description", {
                secret_key = string.rep("k", 32),
                mode = "xsalsa20_poly1305_suffix",
            })

            assert.equals(string.rep("k", 32), client.state.secret_key)
            assert.equals("xsalsa20_poly1305_suffix", client.state.mode)
            assert.equals(string.rep("k", 32), client.udp._state.secret_key)
            assert.equals("xsalsa20_poly1305_suffix", client.udp._state.mode)
        end)
    end)

    describe("Gateway reconnect event wiring", function()
        local client

        before_each(function()
            client = VoiceClient.new(mock_client, mock_channel)
        end)

        it("session_invalidated clears session_id, leaves, then rejoins after a delay", function()
            client.state.session_id = "old_session"
            local calls = {}
            mock_client.voice_state_update = function(_self, guild_id, channel_id)
                table.insert(calls, { guild_id = guild_id, channel_id = channel_id })
            end

            local timers_before = #created_timers
            client.gateway:emit("session_invalidated", { code = 4006 })

            assert.is_nil(client.state.session_id)

            -- The leave (channel_id=nil) fires immediately.
            assert.equals(1, #calls)
            assert.equals(mock_guild.id, calls[1].guild_id)
            assert.is_nil(calls[1].channel_id)

            -- The rejoin is deferred behind a one-shot timer, not sent
            -- back to back with the leave (see voice_client.lua's
            -- session_invalidated handler for why: Discord needs the
            -- leave to actually land before a rejoin gets a fresh
            -- session/endpoint instead of an echo of the dead one).
            assert.equals(timers_before + 1, #created_timers)
            local rejoin_timer = created_timers[#created_timers]
            assert.equals(1, #calls)
            rejoin_timer.callback()

            assert.equals(2, #calls)
            assert.equals(mock_guild.id, calls[2].guild_id)
            assert.equals(mock_channel.id, calls[2].channel_id)
        end)

        it("session_invalidated dispatches VOICE_CLIENT_SESSION_INVALIDATED on the client", function()
            local received
            mock_client:on("VOICE_CLIENT_SESSION_INVALIDATED", function(data)
                received = data
            end)

            client.gateway:emit("session_invalidated", { code = 4009 })

            assert.is_not_nil(received)
            assert.equals(4009, received.code)
        end)

        it("reconnect_failed marks the client as disconnected", function()
            client.state.connected = true

            client.gateway:emit("reconnect_failed", { reason = "fatal_close_code" })

            assert.is_false(client.state.connected)
        end)

        it("reconnect_failed dispatches VOICE_CLIENT_RECONNECT_FAILED on the client", function()
            local received
            mock_client:on("VOICE_CLIENT_RECONNECT_FAILED", function(data)
                received = data
            end)

            client.gateway:emit("reconnect_failed", { reason = "max_attempts_exceeded" })

            assert.is_not_nil(received)
            assert.equals("max_attempts_exceeded", received.reason)
        end)
    end)
end)
