import asyncio
from kaironagent.app import KaironAgentApp
from kaironagent.config import AppConfig


def test_screen_summary_goes_to_mobile_text_not_telegram(monkeypatch):
    cfg = AppConfig()
    cfg.groq_api_key = ""
    app = KaironAgentApp(config=cfg)

    dispatched = []

    async def fake_dispatch(name, arguments, config=None):
        dispatched.append((name, arguments))
        if name == "analyze_screen":
            return {
                "status": "ok",
                "ocr_text": "Derleme tamamlandi\n0 error",
                "telegram_status": "",
            }
        return {"status": "ok"}

    monkeypatch.setattr("kaironagent.app.dispatch_tool", fake_dispatch)

    speech, report = asyncio.run(app._execute_task("ekrandaki şeyleri özetle"))

    assert dispatched == [("analyze_screen", {"custom_question": "ekrandaki şeyleri özetle", "send_telegram": False})]
    assert "mobil" in speech.lower()
    assert "Derleme tamamlandi" in report


def test_screenshot_command_sends_image_to_telegram(monkeypatch):
    cfg = AppConfig()
    cfg.groq_api_key = ""
    app = KaironAgentApp(config=cfg)

    dispatched = []

    async def fake_dispatch(name, arguments, config=None):
        dispatched.append((name, arguments))
        if name == "capture_screen":
            return {"status": "ok", "path": "C:/tmp/Ekran_Goruntusu.png"}
        if name == "send_telegram":
            return {"status": "ok", "message": "Gonderildi"}
        return {"status": "ok"}

    monkeypatch.setattr("kaironagent.app.dispatch_tool", fake_dispatch)

    speech, report = asyncio.run(app._execute_task("ekran görüntüsü al"))

    assert dispatched == [
        ("capture_screen", {"save_filename": "Ekran_Goruntusu.png", "folder": "desktop"}),
        ("send_telegram", {"message": "Kairon Ekran Görüntüsü", "photo_path": "C:/tmp/Ekran_Goruntusu.png"}),
    ]
    assert "telegram" in speech.lower()
    assert "Telegram:" in report


def test_deliver_result_emits_inbox_and_realtime_report_event(monkeypatch):
    app = KaironAgentApp()
    app.owner_id = "user-123"
    events = []

    async def fake_say(text):
        events.append(("say", text))
        return True

    async def fake_inbox(title, body, user_id=None):
        events.append(("inbox", title, body, user_id))
        return True

    async def fake_broadcast(event, payload):
        events.append(("broadcast", event, payload))
        return True

    monkeypatch.setattr(app.supabase, "say", fake_say)
    monkeypatch.setattr(app.supabase, "send_inbox_summary", fake_inbox)
    monkeypatch.setattr(app.realtime, "send_broadcast", fake_broadcast)

    asyncio.run(app._deliver_result("ekrandaki şeyleri özetle", "Kısa özet", "Detaylı ekran özeti metni"))

    assert ("inbox", "Özet: ekrandaki şeyleri özetle", "Detaylı ekran özeti metni", "user-123") in events
    assert (
        "broadcast",
        "pc_report_ready",
        {
            "title": "Özet: ekrandaki şeyleri özetle",
            "body": "Detaylı ekran özeti metni",
            "kind": "summary",
            "user_id": "user-123",
        },
    ) in events
