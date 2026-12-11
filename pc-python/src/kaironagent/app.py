"""
KaironAgent Ana Uygulama Döngüsü
- Modern GUI arayüzü (Tkinter + QR + Canlı Günlük).
- Supabase ile periyodik heartbeat gönderir (pc_agent_state).
- pc_commands tablosunu yoklar, komutları doğrular ve durum makinesini işletir.
- Sistem tepsisi ve masaüstü arayüzü sunar.
"""

import sys
import socket
import signal
import asyncio
import logging
import threading
import json
import re
from pathlib import Path
from typing import Optional, Any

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
            kind = str(payload.get("kind") or "").lower()
            if kind == "gesture":
                asyncio.create_task(self._handle_lan_command(payload))
            else:
                utt = (payload.get("utterance") or "").strip()
                if utt:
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
            await self._deliver_result(utt, result_msg, summary_body)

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

        # 2. Mobil Uygulamaya Ozet Raporu Gonder (app_inbox)
        task_title = (task_title_raw or "").strip()
        for pfix in ["/ajan-yap", "/ajanyap", "/pc", "ajan yap", "ajan:"]:
            if task_title.lower().startswith(pfix):
                task_title = task_title[len(pfix):].strip()
        inbox_title = f"Özet: {task_title[:45]}" if task_title else "PC Ajanı Raporu"
        await self.supabase.send_inbox_summary(
            title=inbox_title,
            body=summary_body or result_msg,
            user_id=self.owner_id
        )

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
                self.local_ip = get_local_lan_ip()
                self.mac_address = get_active_mac_address(self.local_ip)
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
                    "3. Kullanıcı bir dosyayı (PDF, Word, metin belgesi, resim) 'gönder', 'telegrama at' veya 'telefona ilet' dediğinde 'send_telegram' aracını file_path parametresi ile çağırarak dosyayı kullanıcının Telegram'ına doğrudan ilet.\n"
                    "4. Kullanıcı bir belgenin özetini, ekran analizini veya dosya içeriklerini sorduğunda sonucu detaylı ve net bir metin özeti olarak hazırla. Bu özetler otomatik olarak kullanıcının mobil uygulamasındaki 'Gelen Kutusu & Özetler' ekranına iletilir.\n"
                    "5. Robotun seslendirmesi için son cevabın net, kısa ve Türkçe olsun. Markdown madde işareti (*, #, -) ve emoji kullanma."
                )

                messages = [
                    {"role": "system", "content": system_prompt},
                    {"role": "user", "content": clean_text}
                ]

                executed_tools_log = []

                # Çok adımlı araç yürütme döngüsü (En fazla 4 adım)
                for step in range(4):
                    resp = await client.chat.completions.create(
                        model=self.config.planner.model,
                        messages=messages,
                        tools=AGENT_TOOLS,
                        tool_choice="auto",
                        max_tokens=300,
                        temperature=0.1
                    )
                    assistant_msg = resp.choices[0].message
                    messages.append(assistant_msg)

                    if not assistant_msg.tool_calls:
                        # Araç çağrısı yok, nihai cevap üretildi
                        final_reply = (assistant_msg.content or "").strip()
                        # Markdown temizliği (TTS için)
                        clean_say = re.sub(r'[*#_`~>]', '', final_reply).strip()
                        clean_say = " ".join(clean_say.split())

                        report_parts = [f"Görev: {clean_text}"]
                        if executed_tools_log:
                            report_parts.append("\nYürütülen Sistem Araçları:")
                            for t_log in executed_tools_log:
                                report_parts.append(f"  • {t_log}")
                        report_parts.append(f"\nSonuç:\n{final_reply}")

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

        # 1) Ekran Görüntüsü / OCR Analizi / Telegram
        if any(w in u_lower for w in ["ekran", "görüntü", "goruntu", "screenshot", "ss al", "resmini al"]):
            is_telegram = any(w in u_lower for w in ["telegram", "fotoğraf", "resim olarak"])
            if any(w in u_lower for w in ["analiz", "durum", "bitti mi", "çalışıyor mu", "ocr", "özet", "ozet"]):
                res = await dispatch_tool("analyze_screen", {"custom_question": clean_text, "send_telegram": is_telegram}, config=self.config)
                speech = "Ekran analiz edildi, durum mobil gelen kutunuza iletildi."
                report = f"Ekran Analizi ve OCR:\n{res.get('ocr_text', '')[:1200]}\n\n{res.get('telegram_status', '')}"
                return speech, report
            else:
                res = await dispatch_tool("capture_screen", {"save_filename": "Ekran_Goruntusu.png", "folder": "desktop"}, config=self.config)
                if is_telegram and res.get("status") == "ok":
                    tg_res = await dispatch_tool("send_telegram", {"message": "Ekran görüntüsü", "photo_path": res.get("path")}, config=self.config)
                    return f"Ekran görüntüsü alındı ve Telegram'a gönderildi.", f"Telegram: {tg_res.get('message')}"
                return res.get("message", "Ekran görüntüsü masaüstüne kaydedildi."), str(res)

        # 2) Dosya Listeleme / Sayma (kaç tane, listele, göster)
        if any(w in u_lower for w in ["kaç", "kac", "say", "listele", "neler var", "ne var", "adlarını", "isimlerini"]):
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
    lock_socket = acquire_single_instance_lock()
    if not lock_socket:
        logger.warning("[!] KaironAgent zaten bu bilgisayarda arka planda çalışıyor. İkinci oturum açılmadı.")
        return

    is_headless = "--headless" in sys.argv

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

if __name__ == "__main__":
    main()
