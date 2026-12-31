"""Zero-dependency local mock Discord REST (HTTP/1.1) and Gateway (RFC 6455 WS) server.

Supports:
  - Plain JSON WebSocket text frames (discord.js, discord.lua)
  - zlib-stream binary WebSocket frames (discord.py default `?compress=zlib-stream`)
  - Deterministic READY + GUILD_CREATE hydration followed by triggerable MESSAGE_CREATE burst
  - HTTP/1.1 keep-alive REST endpoints including deterministic 429 retry-after test channel
"""

from __future__ import annotations

import argparse
import asyncio
import base64
import hashlib
import json
import struct
import time
import urllib.parse
import zlib
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

try:
    from .fixtures import (
        RATE_LIMIT_CHANNEL_ID,
        channel_id_for,
        guild_id_for,
        make_application,
        make_bot_user,
        make_gateway_bot_payload,
        make_guild_create,
        make_message_create,
        make_ready_payload,
        make_rest_message_response,
        user_id_for,
    )
except ImportError:  # pragma: no cover - direct script execution
    from fixtures import (  # type: ignore[no-redef]
        RATE_LIMIT_CHANNEL_ID,
        channel_id_for,
        guild_id_for,
        make_application,
        make_bot_user,
        make_gateway_bot_payload,
        make_guild_create,
        make_message_create,
        make_ready_payload,
        make_rest_message_response,
        user_id_for,
    )

WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
WS_OP_CONT = 0x0
WS_OP_TEXT = 0x1
WS_OP_BINARY = 0x2
WS_OP_CLOSE = 0x8
WS_OP_PING = 0x9
WS_OP_PONG = 0xA


def _json_dumps_bytes(payload: Any) -> bytes:
    return json.dumps(payload, separators=(",", ":")).encode("utf-8")


def _encode_ws_frame(opcode: int, payload: bytes) -> bytes:
    length = len(payload)
    first = 0x80 | opcode
    if length < 126:
        header = struct.pack("!BB", first, length)
    elif length < 65536:
        header = struct.pack("!BBH", first, 126, length)
    else:
        header = struct.pack("!BBQ", first, 127, length)
    return header + payload


async def _read_ws_frame(reader: asyncio.StreamReader) -> tuple[int, bytes] | None:
    fragments: list[bytes] = []
    message_opcode: int | None = None

    while True:
        try:
            head = await reader.readexactly(2)
        except (asyncio.IncompleteReadError, ConnectionResetError, BrokenPipeError):
            return None

        b0, b1 = head[0], head[1]
        fin = (b0 & 0x80) != 0
        opcode = b0 & 0x0F
        masked = (b1 & 0x80) != 0
        length = b1 & 0x7F

        if length == 126:
            ext = await reader.readexactly(2)
            (length,) = struct.unpack("!H", ext)
        elif length == 127:
            ext = await reader.readexactly(8)
            (length,) = struct.unpack("!Q", ext)

        mask_key = await reader.readexactly(4) if masked else None
        payload = await reader.readexactly(length) if length > 0 else b""

        if mask_key:
            payload = bytes(b ^ mask_key[i & 3] for i, b in enumerate(payload))

        # Control frames cannot be fragmented and must be handled immediately.
        if opcode >= 0x8:
            return opcode, payload

        if message_opcode is None:
            message_opcode = opcode
        fragments.append(payload)

        if fin:
            return message_opcode, b"".join(fragments)


async def _read_http_headers(
    reader: asyncio.StreamReader,
) -> tuple[str, str, str, dict[str, str]] | None:
    try:
        raw_header = await reader.readuntil(b"\r\n\r\n")
    except (asyncio.IncompleteReadError, asyncio.LimitOverrunError, ConnectionResetError):
        return None

    lines = raw_header[:-4].decode("iso-8859-1").split("\r\n")
    if not lines or not lines[0]:
        return None

    parts = lines[0].split(" ")
    if len(parts) < 3:
        return None
    method, target, version = parts[0], parts[1], parts[2]

    headers: dict[str, str] = {}
    for line in lines[1:]:
        if ":" in line:
            k, v = line.split(":", 1)
            headers[k.strip().lower()] = v.strip()
    return method, target, version, headers


async def _read_chunked_body(reader: asyncio.StreamReader) -> bytes:
    chunks: list[bytes] = []
    while True:
        size_line = await reader.readuntil(b"\r\n")
        size_text = size_line[:-2].split(b";", 1)[0].strip()
        size = int(size_text, 16)
        if size == 0:
            await reader.readuntil(b"\r\n")
            break
        chunks.append(await reader.readexactly(size))
        await reader.readexactly(2)
    return b"".join(chunks)


def _format_http_response(
    status_code: int,
    reason: str,
    body: bytes,
    *,
    headers: dict[str, str] | None = None,
    keep_alive: bool = True,
) -> bytes:
    hdrs = {
        "Content-Type": "application/json",
        "Content-Length": str(len(body)),
        "Connection": "keep-alive" if keep_alive else "close",
    }
    if headers:
        hdrs.update(headers)
    status_line = f"HTTP/1.1 {status_code} {reason}\r\n"
    header_block = "".join(f"{k}: {v}\r\n" for k, v in hdrs.items())
    return (status_line + header_block + "\r\n").encode("iso-8859-1") + body


@dataclass
class MockConfig:
    host: str = "127.0.0.1"
    http_port: int = 0
    ws_port: int = 0
    guilds: int = 5
    channels_per_guild: int = 20
    roles_per_guild: int = 15
    members_per_guild: int = 200
    messages: int = 5000
    auto_messages: bool = False


@dataclass
class GatewaySession:
    writer: asyncio.StreamWriter
    use_zlib_stream: bool
    compressor: Any = None
    ready_sent: asyncio.Event = field(default_factory=asyncio.Event)
    burst_started: bool = False
    closed: bool = False
    write_lock: asyncio.Lock = field(default_factory=asyncio.Lock)

    async def send_raw_payload(self, payload: bytes, *, drain: bool = True) -> None:
        if self.closed:
            return
        async with self.write_lock:
            if self.closed:
                return
            if self.use_zlib_stream and self.compressor is not None:
                data = self.compressor.compress(payload) + self.compressor.flush(zlib.Z_SYNC_FLUSH)
                frame = _encode_ws_frame(WS_OP_BINARY, data)
            else:
                frame = _encode_ws_frame(WS_OP_TEXT, payload)
            self.writer.write(frame)
            if drain:
                await self.writer.drain()

    async def send_raw_batch(self, payloads: list[bytes], flush_every: int = 64) -> None:
        for idx, payload in enumerate(payloads, start=1):
            if self.closed:
                return
            should_drain = (idx % flush_every == 0) or (idx == len(payloads))
            await self.send_raw_payload(payload, drain=should_drain)


class MockDiscordServer:
    def __init__(self, config: MockConfig | None = None) -> None:
        self.config = config or MockConfig()
        self._http_server: asyncio.AbstractServer | None = None
        self._ws_server: asyncio.AbstractServer | None = None
        self.http_port: int = 0
        self.ws_port: int = 0
        self._active_session: GatewaySession | None = None
        self._session_event: asyncio.Event = asyncio.Event()
        self._burst_task: asyncio.Task[None] | None = None

        self._rate_limit_hits: int = 0
        self._rest_seq: int = 0
        self._stats: dict[str, int] = {
            "rest_requests": 0,
            "rest_429": 0,
            "ws_connections": 0,
            "ws_identifies": 0,
            "messages_sent": 0,
        }

        # Pre-serialized immutable payloads shared across targets for identical byte streams.
        self._guild_ids = [guild_id_for(g) for g in range(self.config.guilds)]
        self._guild_payloads: list[bytes] = []
        self._message_payloads: list[bytes] = []
        self._prepare_fixtures()

    def _prepare_fixtures(self) -> None:
        seq = 2
        for g_idx in range(self.config.guilds):
            guild = make_guild_create(
                g_idx,
                self.config.channels_per_guild,
                self.config.roles_per_guild,
                self.config.members_per_guild,
            )
            self._guild_payloads.append(
                _json_dumps_bytes({"op": 0, "s": seq, "t": "GUILD_CREATE", "d": guild})
            )
            seq += 1

        if self.config.guilds > 0 and self.config.channels_per_guild > 0:
            for m_idx in range(self.config.messages):
                g_idx = m_idx % self.config.guilds
                c_idx = (m_idx // self.config.guilds) % self.config.channels_per_guild
                u_idx = m_idx % max(1, self.config.members_per_guild)
                msg = make_message_create(
                    seq=m_idx + 1,
                    guild_id=guild_id_for(g_idx),
                    channel_id=channel_id_for(g_idx, c_idx),
                    author_id=user_id_for(g_idx, u_idx),
                )
                self._message_payloads.append(
                    _json_dumps_bytes({"op": 0, "s": seq, "t": "MESSAGE_CREATE", "d": msg})
                )
                seq += 1

    @property
    def http_origin(self) -> str:
        return f"http://{self.config.host}:{self.http_port}"

    @property
    def http_api_root(self) -> str:
        return f"{self.http_origin}/api"

    @property
    def http_base_v10(self) -> str:
        return f"{self.http_origin}/api/v10"

    @property
    def ws_url(self) -> str:
        return f"ws://{self.config.host}:{self.ws_port}"

    def reset_state(self) -> None:
        self._rate_limit_hits = 0
        self._rest_seq = 0
        self._stats = {
            "rest_requests": 0,
            "rest_429": 0,
            "ws_connections": 0,
            "ws_identifies": 0,
            "messages_sent": 0,
        }
        self._active_session = None
        self._session_event = asyncio.Event()
        if self._burst_task and not self._burst_task.done():
            self._burst_task.cancel()
        self._burst_task = None

    async def start(self) -> None:
        self._http_server = await asyncio.start_server(
            self._handle_http_client, self.config.host, self.config.http_port
        )
        self._ws_server = await asyncio.start_server(
            self._handle_ws_client, self.config.host, self.config.ws_port
        )
        self.http_port = self._http_server.sockets[0].getsockname()[1]
        self.ws_port = self._ws_server.sockets[0].getsockname()[1]

    async def stop(self) -> None:
        if self._burst_task and not self._burst_task.done():
            self._burst_task.cancel()
            try:
                await self._burst_task
            except asyncio.CancelledError:
                pass
        if self._active_session and not self._active_session.closed:
            self._active_session.closed = True
            self._active_session.writer.close()
        if self._http_server:
            self._http_server.close()
            await self._http_server.wait_closed()
        if self._ws_server:
            self._ws_server.close()
            await self._ws_server.wait_closed()

    async def _send_message_burst(self, session: GatewaySession) -> None:
        if session.burst_started:
            return
        session.burst_started = True
        try:
            await session.ready_sent.wait()
            await session.send_raw_batch(self._message_payloads, flush_every=64)
            self._stats["messages_sent"] += len(self._message_payloads)
        except (ConnectionResetError, BrokenPipeError, asyncio.CancelledError):
            return

    async def _handle_http_client(
        self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter
    ) -> None:
        try:
            while True:
                parsed = await _read_http_headers(reader)
                if parsed is None:
                    break
                method, target, version, headers = parsed

                if headers.get("transfer-encoding", "").lower() == "chunked":
                    body = await _read_chunked_body(reader)
                else:
                    content_length = int(headers.get("content-length", "0") or 0)
                    body = await reader.readexactly(content_length) if content_length > 0 else b""

                conn_hdr = headers.get("connection", "").lower()
                keep_alive = (version == "HTTP/1.1" and conn_hdr != "close") or (
                    version == "HTTP/1.0" and conn_hdr == "keep-alive"
                )

                path = urllib.parse.urlsplit(target).path
                status, reason, resp_body, resp_headers = await self._route_http(
                    method, path, body
                )
                writer.write(
                    _format_http_response(
                        status,
                        reason,
                        resp_body,
                        headers=resp_headers,
                        keep_alive=keep_alive,
                    )
                )
                await writer.drain()
                if not keep_alive:
                    break
        except (ConnectionResetError, BrokenPipeError, asyncio.IncompleteReadError):
            pass
        finally:
            writer.close()
            try:
                await writer.wait_closed()
            except Exception:
                pass

    async def _route_http(
        self, method: str, path: str, body: bytes
    ) -> tuple[int, str, bytes, dict[str, str]]:
        self._stats["rest_requests"] += 1

        if method == "GET" and path == "/bench/health":
            return (
                200,
                "OK",
                _json_dumps_bytes(
                    {
                        "ok": True,
                        "http_url": self.http_base_v10,
                        "ws_url": self.ws_url,
                        "stats": self._stats,
                    }
                ),
                {},
            )

        if method == "POST" and path == "/bench/reset":
            self.reset_state()
            return 200, "OK", _json_dumps_bytes({"ok": True}), {}

        if method == "POST" and path == "/bench/start-messages":
            try:
                await asyncio.wait_for(self._session_event.wait(), timeout=10.0)
            except asyncio.TimeoutError:
                return (
                    409,
                    "Conflict",
                    _json_dumps_bytes({"ok": False, "error": "no active gateway session"}),
                    {},
                )
            session = self._active_session
            if session is None or session.closed:
                return (
                    409,
                    "Conflict",
                    _json_dumps_bytes({"ok": False, "error": "gateway session closed"}),
                    {},
                )
            await asyncio.wait_for(session.ready_sent.wait(), timeout=10.0)
            if self._burst_task is None or self._burst_task.done():
                self._burst_task = asyncio.create_task(self._send_message_burst(session))
            return (
                200,
                "OK",
                _json_dumps_bytes({"ok": True, "messages": len(self._message_payloads)}),
                {},
            )

        if method == "GET" and path == "/api/v10/gateway":
            return 200, "OK", _json_dumps_bytes({"url": self.ws_url}), {}

        if method == "GET" and path == "/api/v10/gateway/bot":
            return 200, "OK", _json_dumps_bytes(make_gateway_bot_payload(self.ws_url)), {}

        if method == "GET" and path == "/api/v10/users/@me":
            return 200, "OK", _json_dumps_bytes(make_bot_user()), {}

        if method == "GET" and path in (
            "/api/v10/applications/@me",
            "/api/v10/oauth2/applications/@me",
        ):
            return 200, "OK", _json_dumps_bytes(make_application()), {}

        if method == "POST" and path.startswith("/api/v10/channels/") and path.endswith("/messages"):
            parts = path.split("/")
            # ["", "api", "v10", "channels", "{channel_id}", "messages"]
            channel_id = parts[4] if len(parts) >= 6 else "0"
            if channel_id == RATE_LIMIT_CHANNEL_ID and self._rate_limit_hits == 0:
                self._rate_limit_hits += 1
                self._stats["rest_429"] += 1
                rl_body = _json_dumps_bytes(
                    {
                        "message": "You are being rate limited.",
                        "retry_after": 0.05,
                        "global": False,
                    }
                )
                rl_headers = {
                    "Via": "1.1 mock-discord",
                    "Retry-After": "0.05",
                    "X-RateLimit-Limit": "1",
                    "X-RateLimit-Remaining": "0",
                    "X-RateLimit-Reset": f"{time.time() + 0.05:.3f}",
                    "X-RateLimit-Reset-After": "0.05",
                    "X-RateLimit-Bucket": "bench-429-bucket",
                    "X-RateLimit-Scope": "user",
                }
                return 429, "Too Many Requests", rl_body, rl_headers

            self._rest_seq += 1
            content = "bench"
            if body:
                try:
                    parsed_body = json.loads(body.decode("utf-8"))
                    if isinstance(parsed_body, dict) and isinstance(parsed_body.get("content"), str):
                        content = parsed_body["content"]
                except Exception:
                    pass
            msg_body = _json_dumps_bytes(make_rest_message_response(channel_id, self._rest_seq, content))
            ok_headers = {
                "Via": "1.1 mock-discord",
                "X-RateLimit-Limit": "10000",
                "X-RateLimit-Remaining": "9999",
                "X-RateLimit-Reset": f"{time.time() + 0.01:.3f}",
                "X-RateLimit-Reset-After": "0.01",
                "X-RateLimit-Bucket": "bench-msg-bucket",
            }
            return 200, "OK", msg_body, ok_headers

        return 404, "Not Found", _json_dumps_bytes({"message": f"Unknown route: {method} {path}"}), {}

    async def _handle_ws_client(
        self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter
    ) -> None:
        session: GatewaySession | None = None
        try:
            parsed = await _read_http_headers(reader)
            if parsed is None:
                return
            _method, target, _version, headers = parsed
            ws_key = headers.get("sec-websocket-key")
            if not ws_key:
                writer.write(
                    _format_http_response(
                        400, "Bad Request", b'{"error":"missing Sec-WebSocket-Key"}', keep_alive=False
                    )
                )
                await writer.drain()
                return

            accept_raw = hashlib.sha1((ws_key + WS_GUID).encode("ascii")).digest()
            accept_val = base64.b64encode(accept_raw).decode("ascii")
            handshake = (
                "HTTP/1.1 101 Switching Protocols\r\n"
                "Upgrade: websocket\r\n"
                "Connection: Upgrade\r\n"
                f"Sec-WebSocket-Accept: {accept_val}\r\n\r\n"
            ).encode("iso-8859-1")
            writer.write(handshake)
            await writer.drain()

            query = urllib.parse.parse_qs(urllib.parse.urlsplit(target).query)
            use_zlib_stream = "zlib-stream" in query.get("compress", [])
            compressor = zlib.compressobj(level=1) if use_zlib_stream else None

            session = GatewaySession(
                writer=writer,
                use_zlib_stream=use_zlib_stream,
                compressor=compressor,
            )
            self._active_session = session
            self._session_event.set()
            self._stats["ws_connections"] += 1

            hello = _json_dumps_bytes({"op": 10, "d": {"heartbeat_interval": 41250}})
            await session.send_raw_payload(hello)

            while True:
                frame = await _read_ws_frame(reader)
                if frame is None:
                    break
                opcode, payload = frame

                if opcode == WS_OP_CLOSE:
                    try:
                        async with session.write_lock:
                            writer.write(_encode_ws_frame(WS_OP_CLOSE, payload[:2]))
                            await writer.drain()
                    except Exception:
                        pass
                    break

                if opcode == WS_OP_PING:
                    async with session.write_lock:
                        writer.write(_encode_ws_frame(WS_OP_PONG, payload))
                        await writer.drain()
                    continue

                if opcode == WS_OP_PONG:
                    continue

                if opcode in (WS_OP_TEXT, WS_OP_BINARY):
                    try:
                        msg = json.loads(payload.decode("utf-8"))
                    except Exception:
                        continue
                    op = msg.get("op")
                    if op == 1:  # HEARTBEAT
                        await session.send_raw_payload(_json_dumps_bytes({"op": 11, "d": None}))
                    elif op == 2:  # IDENTIFY
                        self._stats["ws_identifies"] += 1
                        ready = _json_dumps_bytes(
                            {
                                "op": 0,
                                "s": 1,
                                "t": "READY",
                                "d": make_ready_payload(self.ws_url, self._guild_ids),
                            }
                        )
                        await session.send_raw_payload(ready, drain=True)
                        await session.send_raw_batch(self._guild_payloads, flush_every=16)
                        session.ready_sent.set()
                        if self.config.auto_messages:
                            self._burst_task = asyncio.create_task(self._send_message_burst(session))
        except (ConnectionResetError, BrokenPipeError, asyncio.IncompleteReadError):
            pass
        finally:
            if session is not None:
                session.closed = True
            writer.close()
            try:
                await writer.wait_closed()
            except Exception:
                pass


async def _run_cli(args: argparse.Namespace) -> None:
    cfg = MockConfig(
        host=args.host,
        http_port=args.http_port,
        ws_port=args.ws_port,
        guilds=args.guilds,
        channels_per_guild=args.channels_per_guild,
        roles_per_guild=args.roles_per_guild,
        members_per_guild=args.members_per_guild,
        messages=args.messages,
        auto_messages=args.auto_messages,
    )
    server = MockDiscordServer(cfg)
    await server.start()
    info = {
        "http_origin": server.http_origin,
        "http_api_root": server.http_api_root,
        "http_base_v10": server.http_base_v10,
        "ws_url": server.ws_url,
    }
    if args.ready_file:
        Path(args.ready_file).write_text(json.dumps(info), encoding="utf-8")
    print(json.dumps(info), flush=True)
    try:
        while True:
            await asyncio.sleep(3600)
    except (KeyboardInterrupt, asyncio.CancelledError):
        pass
    finally:
        await server.stop()


def main() -> None:
    parser = argparse.ArgumentParser(description="Local mock Discord REST + Gateway server")
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--http-port", type=int, default=0)
    parser.add_argument("--ws-port", type=int, default=0)
    parser.add_argument("--guilds", type=int, default=5)
    parser.add_argument("--channels-per-guild", type=int, default=20)
    parser.add_argument("--roles-per-guild", type=int, default=15)
    parser.add_argument("--members-per-guild", type=int, default=200)
    parser.add_argument("--messages", type=int, default=5000)
    parser.add_argument("--auto-messages", action="store_true")
    parser.add_argument("--ready-file", default="")
    args = parser.parse_args()
    asyncio.run(_run_cli(args))


if __name__ == "__main__":
    main()
