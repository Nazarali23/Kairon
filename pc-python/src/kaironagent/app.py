"""
KaironAgent Ana Uygulama Döngüsü
- Modern GUI arayüzü (Tkinter + QR + Canlı Günlük).
- Supabase ile periyodik heartbeat gönderir (pc_agent_state).
- pc_commands tablosunu yoklar, komutları doğrular ve durum makinesini işletir.
- Sistem tepsisi ve masaüstü arayüzü sunar.
"""

import os
import sys
import socket
import signal
import asyncio
import logging
import threading
import json
import re
import tempfile
import time
from pathlib import Path
from typing import Optional, Any, Dict, List

from .config import load_config, AppConfig
from .cloud.supabase import SupabaseClient
from .cloud.realtime import SupabaseRealtimeClient, LocalLanServer, get_local_lan_ip, get_active_mac_address
from .cloud.models import Command, CommandStatus
from .security.signing import SigningVerifier
from .ui.pairing_dialog import PairingHelper
from .tools import (
    AGENT_TOOLS,
    dispatch_tool,
    tool_list_files,
    tool_create_file,
    tool_create_folder,
    tool_delete_file,
    tool_organize_files,
    tool_open_app,
    resolve_folder
)

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [%(levelname)s] %(name)s: %(message)s",
    datefmt="%H:%M:%S"
)
logging.getLogger("httpx").setLevel(logging.WARNING)
logging.getLogger("httpcore").setLevel(logging.WARNING)
logging.getLogger("groq").setLevel(logging.WARNING)
logger = logging.getLogger("kaironagent")

class KaironAgentApp:
    def __init__(self, config: Optional[AppConfig] = None):
        self.config = config or load_config()
        self.running = False
        self.is_connected = True
        self.owner_id: Optional[str] = None
        self.gui: Optional[Any] = None
        self.supabase = SupabaseClient(
            supabase_url=self.config.cloud.supabase_url,
            service_role_key=self.config.service_role_key
        )
        self.verifier = SigningVerifier(
            secret=self.config.hmac_secret,
            window_seconds=max(self.config.security.timestamp_window_s, 86400)
        )
        self.local_ip = get_local_lan_ip()
        self.mac_address = get_active_mac_address(self.local_ip)
        self._cmd_wake: Optional[asyncio.Event] = None
        self._seen_lan_nonces: set[str] = set()
        self.robot_lan_ip: Optional[str] = None
        self.realtime = SupabaseRealtimeClient(
            supabase_url=self.config.cloud.supabase_url,
            api_key=self.config.service_role_key,
            on_pc_command_event=self._wake_poll,
            on_broadcast_event=self._on_realtime_broadcast,
            owner_id_getter=lambda: self.owner_id,
            lan_port=8765,
        )
        self.lan_server = LocalLanServer(
            port=8765,
            owner_id_getter=lambda: self.owner_id,
            on_command=self._handle_lan_command,
        )

    def _wake_poll(self) -> None:
        if self._cmd_wake:
            self._cmd_wake.set()

    async def _on_realtime_broadcast(self, event: str, payload: dict) -> None:
        if event == "robot_state_live":
            ip = payload.get("ip")
            if ip:
                self.robot_lan_ip = ip
        elif event == "pc_cmd":
            req_owner = str(payload.get("owner_id") or payload.get("user_id") or "").strip()
            if self.owner_id and req_owner and req_owner != self.owner_id:
                logger.warning(
                    f"[RT !] Sahip UUID uyusmuyor (Istek={req_owner[:8]} != PC={self.owner_id[:8]}), "
                    "robotu /unpair ile ayni hesapla eslestirin."
                )
                return
            kind = str(payload.get("kind") or "").lower()
            if kind == "gesture":
                logger.info(f"[RT PC_CMD] Sunum/gesture yakalandi: {payload.get('action')}")
                asyncio.create_task(self._handle_lan_command(payload))
            else:
                utt = (payload.get("utterance") or "").strip()
                if utt:
                    logger.info(f"[RT PC_CMD] Bulut komutu yakalandi: '{utt}'")
                    asyncio.create_task(self._handle_lan_command(payload))
        elif event == "who_is_there":
            await self.realtime.send_pc_hello()

    async def _handle_lan_command(self, data: dict) -> dict:
        nonce = str(data.get("nonce") or "")
        if nonce and nonce in self._seen_lan_nonces:
            return {"ok": True, "dedup": True}
        if nonce:
            if len(self._seen_lan_nonces) > 200:
                self._seen_lan_nonces.clear()
            self._seen_lan_nonces.add(nonce)

        if str(data.get("kind") or "").lower() == "gesture":
            action = str(data.get("action") or "").strip()
            dt_ms = data.get("delta_ms") or 0
            res = await dispatch_tool("presentation_control", {"action": action}, config=self.config)
            logger.info(f"[AIR-GESTURE ✓] {action} (dt={dt_ms} ms) -> {res.get('message')}")
            return {
                "ok": res.get("status") == "ok",
                "action": action,
                "message": res.get("message", ""),
            }

        utt = str(data.get("utterance") or "").strip()
        if not utt:
            return {"ok": False, "error": "empty_utterance"}
        logger.info(f"[LAN/RT] Anlik PC komutu alindi: '{utt}'")

        async def _run_bg():
            result_msg, summary_body = await self._execute_task(utt)
            logger.info(f"[✓] Anlik gorev tamamlandi: {result_msg}")
            if nonce:
                await self.supabase.mark_command_done_by_nonce(nonce, result_msg)
            await self._deliver_result(utt, result_msg, summary_body)
            await self.realtime.send_broadcast("pc_task_update", {
                "id": str(data.get("nonce") or ""),
                "status": "done",
                "utterance": utt,
                "result": result_msg,
            })

        asyncio.create_task(_run_bg())
        return {"ok": True, "accepted": True}

    async def _deliver_result(self, task_title_raw: str, result_msg: str, summary_body: Optional[str]) -> None:
        # 1. Robot LAN varsa dogrudan veya Realtime Broadcast ile seslendir (en hizli)
        spoken = False
        if self.robot_lan_ip:
            try:
                import httpx
                async with httpx.AsyncClient(timeout=1.5) as cl:
                    r = await cl.post(f"http://{self.robot_lan_ip}/api/config", json={"pending_say": result_msg[:250]})
                    if r.status_code == 200:
                        spoken = True
            except Exception:
                pass
        if not spoken:
            await self.realtime.send_broadcast("say", {"text": result_msg[:250], "op_id": f"pc_{int(asyncio.get_event_loop().time()*1000)}"})
            await self.supabase.say(result_msg)

        # 2. Mobil Uygulamaya Ozet Raporu Gonder (app_inbox + anlik push/broadcast bildirimi)
        task_title = (task_title_raw or "").strip()
        for pfix in ["/ajan-yap", "/ajanyap", "/pc", "ajan yap", "ajan:"]:
            if task_title.lower().startswith(pfix):
                task_title = task_title[len(pfix):].strip()
        inbox_title = f"Özet: {task_title[:45]}" if task_title else "PC Ajanı Raporu"
        report_text = summary_body or result_msg
        await self.supabase.send_inbox_summary(
            title=inbox_title,
            body=report_text,
            user_id=self.owner_id
        )
        await self.realtime.send_broadcast("pc_report_ready", {
            "title": inbox_title,
            "body": report_text[:500],
            "kind": "summary",
            "user_id": self.owner_id or "",
        })

    async def start(self):
        self.running = True
        logger.info("=" * 60)
        logger.info("KaironAgent (PC) başlatılıyor...")
        logger.info(f"Supabase URL: {self.config.cloud.supabase_url}")
        logger.info(f"Ekran Ölçeği: %{int(self.config.cursor.screen_scale * 100)}")
        logger.info(f"Otomatik Onay Dosya Eşiği: {self.config.security.auto_confirm_max_files}")
        logger.info(f"Planlayıcı Model: {self.config.planner.model}")
        logger.info("=" * 60)

        # Cihaz Eşleştirme ve Sahiplik Doğrulaması (Device Claiming)
        def on_pin_generated(pin_code: str):
            if self.gui:
                self.gui.update_pairing_state(is_paired=False, pin_code=pin_code)

        pairing_helper = PairingHelper(self.supabase, on_pin_callback=on_pin_generated)
        self.owner_id = await pairing_helper.ensure_paired()

        if self.gui:
            self.gui.update_pairing_state(is_paired=bool(self.owner_id), owner_id=self.owner_id or "")

        # İlk heartbeat (IP ve WoL MAC adresini de yayinla)
        try:
            robot_owner = await self.supabase.get_robot_owner()
            if robot_owner and self.owner_id and robot_owner != self.owner_id:
                logger.warning(
                    f"[UYARI] Robot Sahibi ({robot_owner[:8]}...) ile PC Sahibi ({self.owner_id[:8]}...) FARKLI! "
                    "Alarmlar/LAN icin robot seri portunda '/unpair' yazip ayni hesapla eslestirin."
                )
        except Exception:
            pass
        hb_ok = await self.supabase.heartbeat(
            online=True,
            busy=False,
            local_ip=self.local_ip,
            mac_address=self.mac_address,
        )
        if self.gui:
            self.gui.set_online_status(hb_ok)

        # Arka plan gorevleri (Realtime WebSocket + LAN Sunucu + Yedek Yoklama + Heartbeat)
        self._cmd_wake = asyncio.Event()
        await self.lan_server.start()
        heartbeat_task = asyncio.create_task(self._heartbeat_loop())
        poll_task = asyncio.create_task(self._poll_loop())
        rt_task = asyncio.create_task(self.realtime.run())

        try:
            await asyncio.gather(heartbeat_task, poll_task, rt_task)
        except asyncio.CancelledError:
            pass
        finally:
            logger.info("Ajan kapatiliyor, durum güncelleniyor...")
            self.realtime.stop()
            await self.lan_server.stop()
            await self.supabase.heartbeat(
                online=False,
                busy=False,
                local_ip=self.local_ip,
                mac_address=self.mac_address,
            )
            if self.gui:
                self.gui.set_online_status(False)

    def stop(self):
        self.running = False

    async def _heartbeat_loop(self):
        """pc_agent_state tablosuna canlılık, LAN IP ve WoL MAC bilgisi atar."""
        while self.running:
            try:
                prev_ip = self.local_ip
                self.local_ip = get_local_lan_ip()
                self.mac_address = get_active_mac_address(self.local_ip)
                if prev_ip != self.local_ip:
                    logger.info(f"[AĞ] PC yerel IP degisti: {prev_ip} -> {self.local_ip}")
                    await self.realtime.send_pc_hello()
                ok = await self.supabase.heartbeat(
                    online=True,
                    busy=False,
                    local_ip=self.local_ip,
                    mac_address=self.mac_address,
                )
                if ok:
                    if not self.is_connected:
                        self.is_connected = True
                        logger.info("[AĞ ✓] İnternet bağlantısı yeniden sağlandı, Supabase aktif.")
                    if self.gui:
                        self.gui.set_online_status(True)
                else:
                    if self.gui:
                        self.gui.set_online_status(False)
            except Exception as e:
                err_str = str(e)
                if "11001" in err_str or "getaddrinfo" in err_str or "ConnectError" in err_str:
                    if self.is_connected:
                        self.is_connected = False
                        logger.warning("[AĞ] İnternet bağlantısı kesildi veya bilgisayar uykudan uyandı. Yeniden bağlanma bekleniyor...")
                    if self.gui:
                        self.gui.set_online_status(False)
                else:
                    logger.warning(f"Heartbeat hatası: {e}")
                    if self.gui:
                        self.gui.set_online_status(False)
            await asyncio.sleep(self.config.cloud.heartbeat_s)

    async def _poll_loop(self):
        """Olay tabanli (Realtime WS tetiklemeli) komut yoklama dongusu. Yedek bekleme 45 sn."""
        while self.running:
            sleep_interval = max(float(self.config.cloud.poll_idle_s), 45.0)

            try:
                pending_cmds = await self.supabase.fetch_pending(limit=10)
                if not self.is_connected:
                    self.is_connected = True
                    logger.info("[AĞ ✓] İnternet bağlantısı yeniden sağlandı, Supabase aktif.")
                if self.gui:
                    self.gui.set_online_status(True)

                if pending_cmds:
                    sleep_interval = self.config.cloud.poll_active_s
                    for cmd in pending_cmds:
                        await self._process_command(cmd)
            except Exception as e:
                err_str = str(e)
                if "11001" in err_str or "getaddrinfo" in err_str or "ConnectError" in err_str:
                    if self.is_connected:
                        self.is_connected = False
                        logger.warning("[AĞ] İnternet bağlantısı kesildi veya bilgisayar uykudan uyandı. Yeniden bağlanma bekleniyor...")
                    if self.gui:
                        self.gui.set_online_status(False)
                    sleep_interval = max(sleep_interval, 25.0)
                else:
                    logger.error(f"Komut yoklama hatası: {e}")

            if self._cmd_wake:
                self._cmd_wake.clear()
                try:
                    await asyncio.wait_for(self._cmd_wake.wait(), timeout=sleep_interval)
                except asyncio.TimeoutError:
                    pass
            else:
                await asyncio.sleep(sleep_interval)

    async def _process_command(self, cmd: Command):
        if cmd.nonce and cmd.nonce in self._seen_lan_nonces:
            logger.info(f"[-] Komut zaten LAN/Realtime uzerinden islendi, atlaniyor: {cmd.nonce}")
            return
        if cmd.nonce:
            if len(self._seen_lan_nonces) > 200:
                self._seen_lan_nonces.clear()
            self._seen_lan_nonces.add(cmd.nonce)

        logger.info(f"[+] Yeni komut yakalandı: ID={cmd.id}, kind={cmd.kind}, utterance='{cmd.utterance}'")

        # 1. Atomik Sahiplenme (Claim)
        claimed = await self.supabase.claim(cmd.id)
        if not claimed:
            logger.info(f"Komut başka bir oturum tarafından alındı, atlanıyor: {cmd.id}")
            return

        # 2. HMAC ve Güvenlik Doğrulaması
        ok, reason = self.verifier.verify(cmd)
        if not ok:
            logger.warning(f"[-] Komut güvenlik kontrolünden geçemedi: {reason}")
            await self.supabase.update_command(
                cmd_id=cmd.id,
                status=CommandStatus.REJECTED,
                error=reason,
                result="Güvenlik doğrulaması başarısız oldu."
            )
            await self.supabase.say("Güvenlik doğrulaması başarısız oldu, işlem reddedildi.")
            return

        logger.info(f"[+] Güvenlik onayı başarılı: {cmd.id}")

        # 3. Görevi Otonom Olarak İcra Et
        result_msg, summary_body = await self._execute_task(cmd.utterance)

        # 4. Durumu Güncelle
        await self.supabase.update_command(
            cmd_id=cmd.id,
            status=CommandStatus.DONE,
            result=result_msg
        )
        logger.info(f"[✓] Görev tamamlandı: {result_msg}")

        # 5. Robota Konuşma Bildirimi ve Mobil Ozet Iletimi
        await self._deliver_result(cmd.utterance, result_msg, summary_body)
        await self.realtime.send_broadcast("pc_task_update", {
            "id": str(cmd.id),
            "status": "done",
            "utterance": cmd.utterance,
            "result": result_msg,
        })

    async def _execute_task(self, utterance: str) -> tuple[str, str]:
        """
        Gelen komut metnini otonom LLM Planlayıcı ve gerçek Windows araçlarıyla icra eder.
        Döndürür: (seslendirilecek_mesaj, detayli_rapor_govdesi)
        """
        clean_text = utterance.strip()
        for prefix in ["/ajan-yap", "/ajanyap", "/pc", "ajan yap", "ajan:"]:
            if clean_text.lower().startswith(prefix):
                clean_text = clean_text[len(prefix):].strip()
                break

        u_lower = clean_text.lower()
        logger.info(f"[PLANLAYICI] İcra edilecek görev: '{clean_text}'")

        # 1. Groq LLM + Tool Calling Motoru (Eğer anahtar varsa)
        if self.config.groq_api_key:
            try:
                from groq import AsyncGroq
                client = AsyncGroq(api_key=self.config.groq_api_key)

                system_prompt = (
                    "Sen Windows bilgisayar üzerinde otonom çalışan ve Kairon robotuna bağlı Kairon PC Ajanısın.\n"
                    "Kullanıcının masaüstü, dosyalar, klasörler ve bilgisayar ile ilgili görevlerini yerine getirmek için elindeki ARAÇLARI (tools) KULLAN.\n"
                    "Önemli Kurallar:\n"
                    "1. Dosya oluşturma, listeleme, silme, okuma, düzenleme gibi işlemleri MUTLAKA ilgili aracı çağırarak yap.\n"
                    "2. Asla aracı çağırmadan 'oluşturdum', 'sildim' veya 'dosya var' gibi uydurma cevaplar verme.\n"
                    "3. EKRAN GÖRÜNTÜSÜ & DOSYA GÖNDERİMİ (TELEGRAM): Kullanıcı ekran görüntüsü alma/çekme veya gönderme ('ekran görüntüsü al', 'screenshot', 'ss al', 'ekranın resmini çek/at') isterse (Telegram kelimesini söylemese bile) MUTLAKA `capture_screen` (veya `analyze_screen(send_telegram=True)`) ve `send_telegram` aracını `file_path` ile çağırarak görüntüyü kullanıcının Telegram'ına gönder. Aynı şekilde PDF/Word/TXT gönderim isteklerini de `send_telegram` ile ilet.\n"
                    "4. EKRAN / BELGE ÖZETİ (MOBİLE METİN): Kullanıcı resim/görüntü istemeden 'ekrandaki şeyleri özetle', 'ekranı özetle', 'ekranda ne var', 'AI IDE bitti mi' veya 'şu dosyayı özetle' gibi metin bazlı özet isterse `analyze_screen(send_telegram=False)` (veya `read_file`) çağır; Telegram'a resim GÖNDERME, okuduğun içeriği net, anlaşılır bir Türkçe **metin özeti** olarak yaz. Bu metin özeti otomatik olarak kullanıcının mobil Gelen Kutusu & Özetler ekranına ve bildirim olarak telefonuna gider.\n"
                    "5. MASAÜSTÜ SİMGE / KLASÖR HİZALAMA: Kullanıcı masaüstündeki simgeleri hizalama/yerleştirme istediğinde `arrange_desktop_icons` çağır. Sağ tarafa kısayollar (`shortcuts`) ve sol tarafa klasör/dosyalar (`folders_and_files`) gibi iki taraflı yerleşim isterse tek çağrıda `left_target` ve `right_target` kullan! Alfabetik isterse `sort_by='alpha'` ver.\n"
                    "6. HIZLI DOSYA ARAMA: Kullanıcı masaüstü, belgeler veya tüm sürücülerde (`C:`, `D:`, `E:`) bir dosya aradığında `list_files` YERİNE doğrudan `search_files(query=..., scope='all_drives')` çağır; bulduğun dosyanın tam yolunu `read_file(file_path=...)` ile okuyup özetle.\n"
                    "7. YALNIZCA tanımlı araçların birebir tam adını kullan (asla boşluklu veya listede olmayan araç adı uydurma). Robotun durum cümlesi ('Bilgisayara tekrar iletti' vb.) gelirse işlem yapmadan kibarca yanıtla.\n"
                    "8. Robotun seslendirmesi için son cevabın net, kısa ve Türkçe olsun. Markdown madde işareti (*, #, -) ve emoji kullanma."
                )

                messages: List[Dict[str, Any]] = [
                    {"role": "system", "content": system_prompt},
                    {"role": "user", "content": clean_text}
                ]

                candidate_models: List[str] = []
                for m in (self.config.planner.model, "openai/gpt-oss-20b", "openai/gpt-oss-120b"):
                    if m and m not in candidate_models:
                        candidate_models.append(m)
                model_idx = 0

                executed_tools_log = []

                # Çok adımlı araç yürütme döngüsü (En fazla 6 adım: arama -> okuma -> özetleme)
                for step in range(6):
                    resp = None
                    while model_idx < len(candidate_models):
                        active_model = candidate_models[model_idx]
                        try:
                            resp = await client.chat.completions.create(
                                model=active_model,
                                messages=messages,
                                tools=AGENT_TOOLS,
                                tool_choice="auto",
                                max_tokens=550,
                                temperature=0.1
                            )
                            break
                        except Exception as call_err:
                            err_l = str(call_err).lower()
                            retryable = any(
                                tok in err_l
                                for tok in (
                                    "tool_use_failed",
                                    "invalid_request_error",
                                    "rate_limit",
                                    "429",
                                    "model_not_found",
                                    "decommissioned",
                                    "error code: 400",
                                )
                            )
                            if retryable and model_idx + 1 < len(candidate_models):
                                next_model = candidate_models[model_idx + 1]
                                logger.warning(
                                    f"[PLANLAYICI] {active_model} araç çağrısı hatası ({call_err}); yedek modele geçiliyor: {next_model}"
                                )
                                model_idx += 1
                                continue
                            raise

                    assistant_msg = resp.choices[0].message
                    asst_entry: Dict[str, Any] = {
                        "role": "assistant",
                        "content": assistant_msg.content or ""
                    }
                    if assistant_msg.tool_calls:
                        asst_entry["tool_calls"] = [
                            {
                                "id": tc.id,
                                "type": "function",
                                "function": {
                                    "name": tc.function.name,
                                    "arguments": tc.function.arguments or "{}",
                                },
                            }
                            for tc in assistant_msg.tool_calls
                        ]
                    messages.append(asst_entry)

                    if not assistant_msg.tool_calls:
                        # Araç çağrısı yok, nihai cevap üretildi
                        final_reply = (assistant_msg.content or "").strip()
                        # Markdown temizliği (TTS için)
                        clean_say = re.sub(r'[*#_`~>]', '', final_reply).strip()
                        clean_say = " ".join(clean_say.split())

                        report_parts = [final_reply]
                        if executed_tools_log:
                            report_parts.append("\n---\nGörev: " + clean_text)
                            report_parts.append("Araçlar: " + " | ".join(executed_tools_log))

                        return clean_say, "\n".join(report_parts)

                    # Araç çağrılarını icra et
                    for tc in assistant_msg.tool_calls:
                        fn_name = tc.function.name
                        try:
                            fn_args = json.loads(tc.function.arguments) if tc.function.arguments else {}
                        except Exception:
                            fn_args = {}

                        logger.info(f"[ARAÇ ÇAĞRISI] {fn_name}({fn_args})")
                        tool_res = await dispatch_tool(fn_name, fn_args, config=self.config)
                        status_str = tool_res.get("message") or tool_res.get("status") or "Tamamlandı"
                        logger.info(f"[ARAÇ SONUCU] {fn_name} -> {status_str}")

                        executed_tools_log.append(f"{fn_name}: {status_str}")

                        messages.append({
                            "role": "tool",
                            "tool_call_id": tc.id,
                            "content": json.dumps(tool_res, ensure_ascii=False)
                        })

            except Exception as e:
                logger.warning(f"Groq araç yürütme hatası, yerel kurallara geçiliyor: {e}")

        # 2. Yerel Kural Tabanlı Güvenli İcra (Fallback)
        target_fol = "desktop"
        if any(w in u_lower for w in ["indirilen", "download"]):
            target_fol = "downloads"
        elif any(w in u_lower for w in ["belge", "doküman", "dokuman", "document"]):
            target_fol = "documents"

        # 0) Anlik Sunum / Ekran Kilidi Komutlari (fallback)
        if any(w in u_lower for w in ["sonraki slayt", "slaytı geç", "slayti gec", "ileri slayt"]):
            res = await dispatch_tool("presentation_control", {"action": "slide_next"}, config=self.config)
            return res.get("message", "Sonraki slayta geçildi."), str(res)
        if any(w in u_lower for w in ["önceki slayt", "onceki slayt", "geri slayt"]):
            res = await dispatch_tool("presentation_control", {"action": "slide_prev"}, config=self.config)
            return res.get("message", "Önceki slayta dönüldü."), str(res)
        if any(w in u_lower for w in ["sunumu durdur", "slaytı durdur", "slayti durdur"]):
            res = await dispatch_tool("presentation_control", {"action": "presentation_stop"}, config=self.config)
            return res.get("message", "Sunum durduruldu."), str(res)
        if any(w in u_lower for w in ["ekranı kilitle", "ekrani kilitle", "bilgisayarı kilitle", "bilgisayari kilitle"]):
            res = await dispatch_tool("presentation_control", {"action": "lock_screen"}, config=self.config)
            return res.get("message", "PC ekranı kilitlendi."), str(res)

        # 1) Ekran Görüntüsü (Telegram) / Ekran OCR Metin Özeti (Mobil)
        if any(w in u_lower for w in ["ekran", "görüntü", "goruntu", "screenshot", "ss al", "resmini", "ekrandaki"]):
            wants_summary = any(w in u_lower for w in [
                "özet", "ozet", "analiz", "durum", "bitti mi", "çalışıyor mu",
                "ocr", "ne var", "neler var", "ne yazıyor", "ne yaziyor", "oku", "neler oluyor"
            ])
            wants_screenshot = any(w in u_lower for w in [
                "ekran görüntüsü", "ekran goruntusu", "görüntü", "goruntu",
                "screenshot", "ss al", "resim", "resmini", "fotoğraf", "fotograf", "foto", "telegram"
            ])
            if wants_summary:
                res = await dispatch_tool("analyze_screen", {"custom_question": clean_text, "send_telegram": wants_screenshot}, config=self.config)
                ocr_raw = (res.get("ocr_text") or "").strip()
                ocr_clean = "\n".join(line.strip() for line in ocr_raw.splitlines() if line.strip())
                summary_text = ocr_clean[:2000] if ocr_clean else "Ekranda okunabilir metin bulunamadı."
                speech = (
                    "Ekran görüntüsü Telegram'a gönderildi ve ekran özeti mobil uygulamanıza iletildi."
                    if wants_screenshot
                    else "Ekrandaki içerikler okundu ve metin özeti mobil uygulamanıza gönderildi."
                )
                tg_note = f"\n\nTelegram: {res.get('telegram_status')}" if res.get("telegram_status") else ""
                report = f"Ekran Özeti:\n{summary_text}{tg_note}"
                return speech, report
            elif wants_screenshot:
                res = await dispatch_tool("capture_screen", {"save_filename": "Ekran_Goruntusu.png", "folder": "desktop"}, config=self.config)
                if res.get("status") == "ok":
                    tg_res = await dispatch_tool("send_telegram", {"message": "Kairon Ekran Görüntüsü", "photo_path": res.get("path")}, config=self.config)
                    tg_msg = tg_res.get("message", "")
                    return "Ekran görüntüsü alındı ve Telegram'a gönderildi.", f"Ekran görüntüsü masaüstüne kaydedildi ve Telegram'a gönderildi.\nTelegram: {tg_msg}"
                return res.get("message", "Ekran görüntüsü alınamadı."), str(res)

        # 1B) Masaustu Simge / Klasor Gorsel Hizalama (tekli veya sag/sol ayri gruplar)
        align_words = ("hizala", "hizali", "hizalı", "yan yana", "yanyana", "alt alta", "altalta")
        place_match = (
            any(w in u_lower for w in ("yerleştir", "yerlestir", "sırala", "sirala", "diz", "taşı", "tasi"))
            and any(k in u_lower for k in ("orta", "yan", "alt", "hizal", "simge", "ikon", "klasör", "klasor", "kısayol", "kisayol", "sağ", "sag", "sol"))
        )
        if any(w in u_lower for w in align_words) or place_match:
            arr_sort = "alpha" if any(w in u_lower for w in ("alfa", "alfabetik", "a-z")) else "visual"
            has_left_right_split = (
                any(w in u_lower for w in ("kısayol", "kisayol"))
                and any(w in u_lower for w in ("sağ", "sag"))
                and "sol" in u_lower
            )
            if has_left_right_split:
                res = await dispatch_tool(
                    "arrange_desktop_icons",
                    {
                        "target": "all",
                        "region": "all",
                        "layout": "vertical",
                        "position": "top_left",
                        "sort_by": arr_sort,
                        "left_target": "folders_and_files",
                        "right_target": "shortcuts",
                    },
                    config=self.config,
                )
                return res.get("message", "Masaüstü kısayolları sağa, klasör ve dosyalar sola yerleştirildi."), str(res)

            if any(w in u_lower for w in ("kısayol", "kisayol")):
                arr_target = "shortcuts"
            elif any(w in u_lower for w in ("simge", "ikon")):
                arr_target = "all"
            elif "dosya" in u_lower and "klasör" not in u_lower and "klasor" not in u_lower:
                arr_target = "files"
            else:
                arr_target = "folders"

            if any(w in u_lower for w in ("ortada", "ortadaki", "tam orta", "merkez")):
                arr_region = "center"
            elif any(w in u_lower for w in ("solda", "sol tarafta")):
                arr_region = "left"
            elif any(w in u_lower for w in ("sağda", "sagda", "sağ tarafta", "sag tarafta")):
                arr_region = "right"
            elif any(w in u_lower for w in ("üstte", "ustte", "üst ortada", "ust ortada")):
                arr_region = "top"
            elif "altta" in u_lower:
                arr_region = "bottom"
            else:
                arr_region = "all"

            arr_layout = "vertical" if any(w in u_lower for w in ("alt alta", "altalta", "dikey")) else "horizontal"
            if any(w in u_lower for w in ("sağ tarafa", "sag tarafa", "sağa", "saga", "sağ üst", "sag ust")):
                arr_pos = "top_right"
                if "alt" not in u_lower:
                    arr_layout = "vertical" if "yan yana" not in u_lower else "horizontal"
            elif any(w in u_lower for w in ("sol tarafa", "sola", "sol üst", "sol ust")):
                arr_pos = "top_left"
            elif any(w in u_lower for w in ("üst orta", "ust orta")):
                arr_pos = "top_center"
            elif any(w in u_lower for w in ("alt orta", "aşağı", "asagi")):
                arr_pos = "bottom_center"
            elif any(w in u_lower for w in ("kenar",)):
                arr_pos = "top_left"
            else:
                arr_pos = "center"

            res = await dispatch_tool(
                "arrange_desktop_icons",
                {
                    "target": arr_target,
                    "region": arr_region,
                    "layout": arr_layout,
                    "position": arr_pos,
                    "sort_by": arr_sort,
                },
                config=self.config,
            )
            return res.get("message", "Masaüstü simgeleri hizalandı."), str(res)

        # 1C) Hizli Dosya Arama & Oku/Ozetle Fallback
        if any(w in u_lower for w in ("ara", "bul")) and any(w in u_lower for w in ("dosya", "belge", "pdf", "word", "sürücü", "surucu", "masaüstü", "masaustu")):
            q_m = re.search(r'["\']([^"\']+)["\']', clean_text) or re.search(r'([\w\sçğıöşüÇĞİÖŞÜ\-]+?)\s+(adlı|adli|isimli)\s+dosy', clean_text, re.IGNORECASE)
            q_str = q_m.group(1).strip() if q_m else clean_text
            scope_val = "all_drives" if any(w in u_lower for w in ("tüm sürücü", "tum surucu", "sürücü", "surucu", "bilgisayar")) else target_fol
            res = await dispatch_tool("search_files", {"query": q_str, "scope": scope_val}, config=self.config)
            matches = res.get("matches") or []
            if matches and any(w in u_lower for w in ("oku", "özet", "ozet", "içerik", "icerik")):
                first_path = matches[0]["path"]
                r_res = await dispatch_tool("read_file", {"file_path": first_path}, config=self.config)
                content = (r_res.get("content") or "").strip()
                if content:
                    snippet = " ".join(content.split())[:400]
                    return f"{matches[0]['name']} bulundu ve özeti çıkarıldı: {snippet}", f"Dosya: {first_path}\n\n{content[:1500]}"
            return res.get("message", "Dosya araması tamamlandı."), str(res)

        # 2) Dosya Listeleme / Sayma (kaç tane, listele, göster)
        if any(w in u_lower for w in ["kaç", "kac", "listele", "neler var", "ne var", "adlarını", "isimlerini", "sayısını", "sayisini"]) or re.search(r'\bsay\b', u_lower):
            ext = "*"
            if "pdf" in u_lower:
                ext = ".pdf"
            elif "txt" in u_lower or "metin" in u_lower:
                ext = ".txt"
            elif "word" in u_lower or "docx" in u_lower:
                ext = ".docx"
            elif "resim" in u_lower or "görsel" in u_lower:
                ext = ".png"
            res = await dispatch_tool("list_files", {"folder": target_fol, "extension": ext}, config=self.config)
            count = res.get("total_count", 0)
            fol_name = "İndirilenler" if target_fol == "downloads" else ("Belgeler" if target_fol == "documents" else "Masaüstü")
            speech = f"{fol_name} klasöründe {count} adet {ext if ext != '*' else ''} dosya bulunuyor."
            files_list = res.get("files", [])
            report = f"{fol_name} Dosya Listesi (Toplam {count}):\n" + "\n".join(f"  • {f}" for f in files_list[:100])
            if len(files_list) > 100:
                report += f"\n  ... ve {len(files_list) - 100} dosya daha."
            return speech, report

        # 3) Dosya Silme (sil, kaldır)
        if any(w in u_lower for w in ["sil", "kaldır", "kaldir", "delete", "remove"]):
            file_match = re.search(r'([\w\-\.]+\.\w+)', clean_text)
            fname = file_match.group(1).strip() if file_match else ""
            if not fname:
                words = clean_text.split()
                for w in words:
                    if "." in w and len(w) > 3:
                        fname = w
                        break
            if fname:
                res = await dispatch_tool("delete_file", {"filename": fname, "folder": target_fol}, config=self.config)
                if res.get("status") == "ok":
                    return f"{fname} dosyası başarıyla silindi.", str(res)
                else:
                    return f"{fname} dosyası bulunamadı.", str(res)

        # 4) Word Belgesi Oluşturma / Düzenleme
        if any(w in u_lower for w in ["word", "docx"]):
            match = re.search(r'["\']([^"\']+)["\']', clean_text) or re.search(r'([\w\-]+)\s+(adında|isimli|adli|adlı)', clean_text)
            fname = match.group(1) if match else "Kairon_Belge"
            res = await dispatch_tool("create_or_edit_word", {"filename": fname, "title": fname, "content": clean_text, "folder": target_fol}, config=self.config)
            return res.get("message", "Word belgesi oluşturuldu."), str(res)

        # 5) Belge Dönüştürme (PDF -> Word, vb.)
        if any(w in u_lower for w in ["çevir", "cevir", "dönüştür", "donustur"]):
            file_match = re.search(r'([\w\-\.]+\.\w+)', clean_text)
            fname = file_match.group(1).strip() if file_match else ""
            target_fmt = "docx" if "word" in u_lower else "txt"
            if fname:
                res = await dispatch_tool("convert_document", {"filename": fname, "target_format": target_fmt, "folder": target_fol}, config=self.config)
                return res.get("message", "Dönüştürme tamamlandı."), str(res)

        # 6) Dosya / Klasör Oluşturma (oluştur, yarat, kaydet)
        if any(w in u_lower for w in ["oluştur", "olustur", "yarat", "yeni dosya", "metin dosyası", "text dosyası"]):
            if "klasör" in u_lower or "folder" in u_lower:
                match = re.search(r'["\']([^"\']+)["\']', clean_text) or re.search(r'(\b\w+\b)\s+(adında|isimli|adli|adlı)', clean_text)
                fol_name = match.group(1) if match else "Yeni Klasör"
                res = await dispatch_tool("create_folder", {"folder_name": fol_name, "parent_folder": target_fol}, config=self.config)
                return f"'{fol_name}' klasörü oluşturuldu.", str(res)
            else:
                match = re.search(r'["\']([^"\']+)["\']', clean_text) or re.search(r'([\w\-]+)\s+(adında|isimli|adli|adlı)', clean_text)
                fname = match.group(1) if match else "Kairon-Not"
                content = ""
                content_match = re.search(r'içine\s+["\']?([^"\']+)["\']?\s+(yaz|kaydet)', clean_text, re.IGNORECASE)
                if content_match:
                    content = content_match.group(1).strip()
                res = await dispatch_tool("create_file", {"filename": fname, "content": content, "folder": target_fol}, config=self.config)
                return f"'{fname}' dosyası oluşturuldu.", str(res)

        # 7) Dosyaları Düzenleme / Toparlama
        if any(w in u_lower for w in ["düzenle", "duzenle", "toparla", "temizle", "kategorize"]):
            res = await dispatch_tool("organize_files", {"pattern": "all", "folder": target_fol}, config=self.config)
            return res.get("message", "Masaüstü düzenlendi."), str(res)

        # 8) Uygulama Başlatma
        if any(w in u_lower for w in ["not defter", "notepad", "hesap makinesi", "calc", "tarayıcı", "chrome"]):
            res = await dispatch_tool("open_application", {"app_name": clean_text}, config=self.config)
            return res.get("message", "Uygulama başlatıldı."), str(res)

        # Genel Yedek
        return f"'{clean_text}' görevi için uygun işlem belirlendi.", f"Görev: {clean_text}"

def _instance_meta_path(port: int = 48199) -> Path:
    return Path(tempfile.gettempdir()) / f"kaironagent_{port}.json"


def _write_instance_meta(is_headless: bool, port: int = 48199) -> None:
    try:
        _instance_meta_path(port).write_text(
            json.dumps({"pid": os.getpid(), "headless": bool(is_headless)}),
            encoding="utf-8",
        )
    except Exception:
        pass


def _find_pid_on_port_nt(port: int) -> Optional[int]:
    if os.name != "nt":
        return None
    try:
        import subprocess

        out = subprocess.check_output(
            ["netstat", "-ano", "-p", "TCP"],
            text=True,
            errors="ignore",
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        )
        for line in out.splitlines():
            parts = line.split()
            if len(parts) >= 5 and parts[1].endswith(f":{port}") and parts[3] == "LISTENING":
                return int(parts[4])
    except Exception:
        pass
    return None


def _terminate_existing_instance(port: int = 48199) -> bool:
    """Portu tutan onceki KaironAgent surecini temizce sonlandirir."""
    target_pid: Optional[int] = None
    try:
        meta_file = _instance_meta_path(port)
        if meta_file.exists():
            data = json.loads(meta_file.read_text(encoding="utf-8"))
            pid = int(data.get("pid") or 0)
            if pid > 0 and pid != os.getpid():
                target_pid = pid
    except Exception:
        pass

    if target_pid is None:
        pid = _find_pid_on_port_nt(port)
        if pid and pid != os.getpid():
            target_pid = pid

    if not target_pid:
        return False

    try:
        if os.name == "nt":
            import subprocess

            subprocess.run(
                ["taskkill", "/PID", str(target_pid), "/F", "/T"],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
            )
        else:
            os.kill(target_pid, signal.SIGTERM)
        for _ in range(20):
            time.sleep(0.15)
            s = acquire_single_instance_lock(port)
            if s is not None:
                s.close()
                return True
    except Exception:
        pass
    return False


def _show_win_msg(title: str, text: str, flags: int = 0x10) -> int:
    if os.name == "nt":
        try:
            import ctypes

            return int(ctypes.windll.user32.MessageBoxW(0, text, title, flags))
        except Exception:
            pass
    return 0


def acquire_single_instance_lock(port: int = 48199) -> Optional[socket.socket]:
    """Aynı anda birden fazla ajan oturumunun çalışmasını engellemek için yerel soket kilidi alır."""
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        s.bind(("127.0.0.1", port))
        s.listen(1)
        return s
    except OSError:
        return None


def main():
    is_headless = "--headless" in sys.argv
    lock_socket = acquire_single_instance_lock()
    if not lock_socket:
        # Onceki oturum headless ise veya kullanici GUI icin degistirmeyi onaylarsa devral
        prev_headless = False
        try:
            meta_file = _instance_meta_path()
            if meta_file.exists():
                prev_headless = bool(json.loads(meta_file.read_text(encoding="utf-8")).get("headless"))
        except Exception:
            pass

        should_replace = False
        if not is_headless:
            if prev_headless or "--replace" in sys.argv:
                should_replace = True
            else:
                ans = _show_win_msg(
                    "KaironAgent",
                    "KaironAgent zaten bu bilgisayarda çalışıyor.\n\nÖnceki oturumu kapatıp yenisini açmak ister misiniz?",
                    0x24,  # MB_YESNO | MB_ICONQUESTION
                )
                should_replace = (ans == 6)  # IDYES

        if should_replace:
            _terminate_existing_instance()
            lock_socket = acquire_single_instance_lock()

        if not lock_socket:
            logger.warning("[!] KaironAgent zaten bu bilgisayarda arka planda çalışıyor. İkinci oturum açılmadı.")
            return

    _write_instance_meta(is_headless)

    try:
        app = KaironAgentApp()

        if is_headless:
            # CLI / Konsol Modu
            loop = asyncio.new_event_loop()
            asyncio.set_event_loop(loop)

            def shutdown(sig, frame):
                logger.info(f"Sinyal alındı ({sig}), durduruluyor...")
                app.stop()
                for task in asyncio.all_tasks(loop):
                    task.cancel()

            signal.signal(signal.SIGINT, shutdown)
            signal.signal(signal.SIGTERM, shutdown)

            try:
                loop.run_until_complete(app.start())
            except KeyboardInterrupt:
                pass
            finally:
                loop.close()
        else:
            # Görsel Masaüstü Uygulaması (GUI Modu)
            from .ui.main_window import AgentMainWindow

            gui = AgentMainWindow(app, on_close_callback=app.stop)
            app.gui = gui

            loop = asyncio.new_event_loop()

            def run_async():
                asyncio.set_event_loop(loop)
                try:
                    loop.run_until_complete(app.start())
                except Exception as e:
                    logger.error(f"Arka plan motor hatası: {e}")

            t = threading.Thread(target=run_async, daemon=True)
            t.start()

            try:
                gui.run()
            except KeyboardInterrupt:
                pass
            finally:
                app.stop()
    except Exception as exc:
        logger.exception("KaironAgent başlatma hatası:")
        try:
            err_log = Path(__file__).resolve().parents[2] / "kaironagent_error.log"
            err_log.write_text(f"{type(exc).__name__}: {exc}\n", encoding="utf-8")
        except Exception:
            pass
        if not is_headless:
            _show_win_msg("KaironAgent Başlatma Hatası", f"Ajan başlatılamadı:\n{exc}", 0x10)
    finally:
        try:
            lock_socket.close()
        except Exception:
            pass

if __name__ == "__main__":
    main()
