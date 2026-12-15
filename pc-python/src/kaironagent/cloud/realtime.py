"""
Supabase Realtime WebSocket (Broadcast + Postgres Changes) ve Yerel LAN HTTP Sunucusu (:8765)
Ekstra dis kutuphane gerektirmez (Python stdlib asyncio + ssl kullanir).
"""

import asyncio
import base64
import json
import logging
import os
import re
import socket
import ssl
import subprocess
import uuid
from typing import Awaitable, Callable, Optional
from urllib.parse import urlparse

logger = logging.getLogger("kaironagent.realtime")

_CACHED_MAC: Optional[str] = None


def get_local_lan_ip() -> str:
    """Bilgisayarin yerel Wi-Fi/LAN IP adresini bulur."""
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.settimeout(0.5)
        s.connect(("8.8.8.8", 80))
        ip = s.getsockname()[0]
        s.close()
        return ip
    except Exception:
        try:
            return socket.gethostbyname(socket.gethostname())
        except Exception:
            return "127.0.0.1"


def get_active_mac_address(lan_ip: Optional[str] = None) -> str:
    """Aktif LAN ag arayuzunun fiziksel MAC adresini (AA:BB:CC:DD:EE:FF) dondurur."""
    global _CACHED_MAC
    if _CACHED_MAC:
        return _CACHED_MAC
    target_ip = lan_ip or get_local_lan_ip()
    try:
        if os.name == "nt":
            out = subprocess.check_output(
                ["ipconfig", "/all"],
                encoding="cp857",
                errors="ignore",
                timeout=3,
            )
            blocks = re.split(r"\r?\n(?=\S)", out)
            for b in blocks:
                if target_ip and target_ip in b:
                    m = re.search(r"([0-9A-Fa-f]{2}(?:-[0-9A-Fa-f]{2}){5})", b)
                    if m:
                        _CACHED_MAC = m.group(1).replace("-", ":").upper()
                        return _CACHED_MAC
    except Exception:
        pass
    node = uuid.getnode()
    mac = ":".join(f"{(node >> shift) & 0xFF:02X}" for shift in range(40, -1, -8))
    _CACHED_MAC = mac
    return mac


class SupabaseRealtimeClient:
    def __init__(
        self,
        supabase_url: str,
        api_key: str,
        on_pc_command_event: Callable[[], None],
        on_broadcast_event: Optional[Callable[[str, dict], Awaitable[None]]] = None,
        owner_id_getter: Optional[Callable[[], Optional[str]]] = None,
        lan_port: int = 8765,
    ):
        self.host = urlparse(supabase_url).netloc
        self.api_key = api_key
        self.on_pc_command_event = on_pc_command_event
        self.on_broadcast_event = on_broadcast_event
        self.owner_id_getter = owner_id_getter
        self.lan_port = lan_port
        self._writer: Optional[asyncio.StreamWriter] = None
        self._running = False
        self._send_lock = asyncio.Lock()

    async def _send_ws_text(self, text: str) -> None:
        if not self._writer:
            return
        async with self._send_lock:
            if not self._writer or self._writer.is_closing():
                return
            data = text.encode("utf-8")
            length = len(data)
            mask = os.urandom(4)
            hdr = bytearray([0x81])
            if length < 126:
                hdr.append(0x80 | length)
            elif length < 65536:
                hdr.append(0x80 | 126)
                hdr.extend([(length >> 8) & 0xFF, length & 0xFF])
            else:
                hdr.append(0x80 | 127)
                hdr.extend(length.to_bytes(8, "big"))
            hdr.extend(mask)
            masked = bytes(data[i] ^ mask[i & 3] for i in range(length))
            self._writer.write(bytes(hdr) + masked)
            await self._writer.drain()

    async def send_broadcast(self, event: str, payload: dict) -> bool:
        try:
            msg = json.dumps({
                "topic": "realtime:kairon_live",
                "event": "broadcast",
                "payload": {"type": "broadcast", "event": event, "payload": payload},
                "ref": "pc_bc",
            })
            await self._send_ws_text(msg)
            return True
        except Exception:
            return False

    async def send_pc_hello(self) -> None:
        ip = get_local_lan_ip()
        mac = get_active_mac_address(ip)
        payload = {
            "ip": ip,
            "port": self.lan_port,
            "mac": mac,
            "pc_name": socket.gethostname(),
            "owner_id": (self.owner_id_getter() if self.owner_id_getter else "") or "",
        }
        await self.send_broadcast("pc_hello", payload)

    async def _read_frame(self, reader: asyncio.StreamReader) -> tuple[int, bytes]:
        b1, b2 = await reader.readexactly(2)
        opcode = b1 & 0x0F
        masked = (b2 & 0x80) != 0
        length = b2 & 0x7F
        if length == 126:
            length = int.from_bytes(await reader.readexactly(2), "big")
        elif length == 127:
            length = int.from_bytes(await reader.readexactly(8), "big")
        mask_key = await reader.readexactly(4) if masked else b""
        payload = await reader.readexactly(length)
        if masked:
            payload = bytes(payload[i] ^ mask_key[i & 3] for i in range(length))
        return opcode, payload

    async def run(self) -> None:
        self._running = True
        backoff = 2.0
        while self._running:
            try:
                if not self.host or not self.api_key:
                    await asyncio.sleep(10.0)
                    continue
                ctx = ssl.create_default_context()
                reader, writer = await asyncio.wait_for(
                    asyncio.open_connection(self.host, 443, ssl=ctx),
                    timeout=8.0,
                )
                self._writer = writer

                ws_key = base64.b64encode(os.urandom(16)).decode("ascii")
                req = (
                    f"GET /realtime/v1/websocket?apikey={self.api_key}&vsn=1.0.0 HTTP/1.1\r\n"
                    f"Host: {self.host}\r\n"
                    "Upgrade: websocket\r\n"
                    "Connection: Upgrade\r\n"
                    f"Sec-WebSocket-Key: {ws_key}\r\n"
                    "Sec-WebSocket-Version: 13\r\n\r\n"
                )
                writer.write(req.encode("ascii"))
                await writer.drain()

                status_line = (await asyncio.wait_for(reader.readline(), timeout=5.0)).decode("utf-8", errors="ignore").strip()
                while True:
                    h = await asyncio.wait_for(reader.readline(), timeout=5.0)
                    if h == b"\r\n" or not h:
                        break
                if "101" not in status_line:
                    raise RuntimeError(f"WebSocket handshake failed: {status_line}")

                # 1. Postgres changes (pc_commands INSERT)
                await self._send_ws_text(json.dumps({
                    "topic": "realtime:pc_cmd_watch",
                    "event": "phx_join",
                    "payload": {
                        "config": {
                            "broadcast": {"self": False},
                            "postgres_changes": [
                                {"event": "INSERT", "schema": "public", "table": "pc_commands"},
                            ],
                        }
                    },
                    "ref": "1",
                }))
                # 2. Broadcast kanali (pc_hello, pc_cmd vb.)
                await self._send_ws_text(json.dumps({
                    "topic": "realtime:kairon_live",
                    "event": "phx_join",
                    "payload": {"config": {"broadcast": {"self": False}}},
                    "ref": "2",
                }))

                logger.info("[RT ✓] Supabase Realtime WebSocket baglandi (anlik komut dinleme aktif)")
                backoff = 2.0
                await self.send_pc_hello()
                # Uyku/kapali moddan donulduyse kuyrukta bekleyen komutlari hemen kontrol et
                self.on_pc_command_event()

                hb_task = asyncio.create_task(self._heartbeat_sender())
                try:
                    while self._running:
                        opcode, payload = await self._read_frame(reader)
                        if opcode == 0x08:
                            break
                        if opcode == 0x09:
                            # PING -> PONG
                            async with self._send_lock:
                                mask = os.urandom(4)
                                L = len(payload)
                                hdr = bytearray([0x8A, 0x80 | L]) + bytearray(mask)
                                writer.write(bytes(hdr) + bytes(payload[i] ^ mask[i & 3] for i in range(L)))
                                await writer.drain()
                            continue
                        if opcode not in (0x01, 0x00) or not payload:
                            continue

                        msg = json.loads(payload.decode("utf-8", errors="replace"))
                        ev = msg.get("event", "")
                        if ev == "postgres_changes":
                            logger.info("[RT] Yeni PC komutu veritabanina dustu -> aninda isleniyor!")
                            self.on_pc_command_event()
                        elif ev == "broadcast":
                            outer = msg.get("payload") or {}
                            b_evt = outer.get("event", "")
                            nested = outer.get("payload")
                            b_data = nested if nested is not None else outer
                            if isinstance(b_data, str):
                                try:
                                    b_data = json.loads(b_data)
                                except Exception:
                                    b_data = {}
                            if self.on_broadcast_event and isinstance(b_data, dict):
                                await self.on_broadcast_event(b_evt, b_data)
                finally:
                    hb_task.cancel()
                    try:
                        writer.close()
                    except Exception:
                        pass
                    self._writer = None

            except asyncio.CancelledError:
                break
            except Exception as e:
                logger.debug(f"[RT] WebSocket baglanti yenilenecek ({e})")
                await asyncio.sleep(backoff)
                backoff = min(backoff * 1.8, 30.0)

    async def _heartbeat_sender(self) -> None:
        while self._running and self._writer:
            await asyncio.sleep(25.0)
            await self._send_ws_text('{"topic":"phoenix","event":"heartbeat","payload":{},"ref":"hb"}')
            await self.send_pc_hello()

    def stop(self) -> None:
        self._running = False
        if self._writer:
            try:
                self._writer.close()
            except Exception:
                pass


class LocalLanServer:
    """ESP32 ve Mobil Uygulama icin <15ms Yerel Ag HTTP Sunucusu (:8765)."""

    def __init__(
        self,
        port: int,
        owner_id_getter: Callable[[], Optional[str]],
        on_command: Callable[[dict], Awaitable[dict]],
    ):
        self.port = port
        self.owner_id_getter = owner_id_getter
        self.on_command = on_command
        self._server: Optional[asyncio.AbstractServer] = None

    async def start(self) -> None:
        self._server = await asyncio.start_server(self._handle_client, "0.0.0.0", self.port)
        ip = get_local_lan_ip()
        logger.info(f"[LAN ✓] PC Ajan yerel HTTP sunucusu hazir: http://{ip}:{self.port}")

    async def stop(self) -> None:
        if self._server:
            self._server.close()
            await self._server.wait_closed()

    async def _handle_client(self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
        try:
            req_line = (await asyncio.wait_for(reader.readline(), timeout=2.0)).decode("utf-8", errors="ignore").strip()
            if not req_line:
                writer.close()
                return
            parts = req_line.split()
            method = parts[0].upper() if len(parts) >= 1 else "GET"
            path = parts[1].split("?")[0] if len(parts) >= 2 else "/"

            headers = {}
            while True:
                line = await asyncio.wait_for(reader.readline(), timeout=2.0)
                if line in (b"\r\n", b"\n", b""):
                    break
                if b":" in line:
                    k, v = line.decode("utf-8", errors="ignore").split(":", 1)
                    headers[k.strip().lower()] = v.strip()

            content_len = int(headers.get("content-length", "0") or "0")
            body_bytes = await asyncio.wait_for(reader.readexactly(content_len), timeout=3.0) if content_len > 0 else b""

            if method == "OPTIONS":
                self._write_http(writer, 204, b"")
                return

            if method == "GET" and path == "/api/ping":
                resp = json.dumps({
                    "ok": True,
                    "device": "kairon-pc",
                    "pc_name": socket.gethostname(),
                    "owner_id": self.owner_id_getter() or "",
                    "port": self.port,
                    "ip": get_local_lan_ip(),
                }).encode("utf-8")
                self._write_http(writer, 200, resp)
                return

            if method == "POST" and path == "/api/command":
                data = json.loads(body_bytes.decode("utf-8") or "{}")
                req_owner = data.get("owner_id") or data.get("user_id") or ""
                my_owner = self.owner_id_getter() or ""
                if my_owner and req_owner and req_owner != my_owner:
                    logger.warning(
                        f"[LAN 403] Sahip UUID uyusmuyor (Istek={req_owner[:8]} != PC={my_owner[:8]})! "
                        "Robot seri portundan '/unpair' yazip ayni hesapla eslestirin."
                    )
                    self._write_http(writer, 403, b'{"ok":false,"error":"owner_mismatch"}')
                    return
                res = await self.on_command(data)
                self._write_http(writer, 200, json.dumps(res, ensure_ascii=False).encode("utf-8"))
                return

            self._write_http(writer, 404, b'{"ok":false,"error":"not_found"}')
        except Exception as e:
            logger.debug(f"[LAN] Istek hatasi: {e}")
        finally:
            try:
                await writer.drain()
                writer.close()
            except Exception:
                pass

    def _write_http(self, writer: asyncio.StreamWriter, code: int, body: bytes) -> None:
        status_txt = {200: "OK", 204: "No Content", 400: "Bad Request", 403: "Forbidden", 404: "Not Found"}.get(code, "OK")
        hdr = (
            f"HTTP/1.1 {code} {status_txt}\r\n"
            "Content-Type: application/json; charset=utf-8\r\n"
            "Access-Control-Allow-Origin: *\r\n"
            "Access-Control-Allow-Methods: GET, POST, OPTIONS\r\n"
            "Access-Control-Allow-Headers: Content-Type, Authorization\r\n"
            f"Content-Length: {len(body)}\r\n"
            "Connection: close\r\n\r\n"
        ).encode("ascii")
        writer.write(hdr + body)
