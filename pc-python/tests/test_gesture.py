import asyncio
from kaironagent import tools
from kaironagent.app import KaironAgentApp


def test_presentation_control_aliases_and_actions(monkeypatch):
    sent_vks = []
    locked = []

    monkeypatch.setattr(tools, "_focus_slideshow_window", lambda: True)
    monkeypatch.setattr(tools, "_send_key_vk", lambda vk: sent_vks.append(vk))
    monkeypatch.setattr(tools, "_lock_windows_screen", lambda: locked.append(True) or True)

    r_next = tools.tool_presentation_control("slide_next")
    r_prev = tools.tool_presentation_control("prev")
    r_stop = tools.tool_presentation_control("presentation_stop")
    r_black = tools.tool_presentation_control("black")
    r_lock = tools.tool_presentation_control("lock_screen")
    r_bad = tools.tool_presentation_control("unknown_action")

    assert r_next["status"] == "ok" and r_next["action"] == "slide_next"
    assert r_prev["status"] == "ok" and r_prev["action"] == "slide_prev"
    assert r_stop["status"] == "ok" and r_stop["action"] == "presentation_stop"
    assert r_black["status"] == "ok" and r_black["action"] == "presentation_black"
    assert r_lock["status"] == "ok" and r_lock["action"] == "lock_screen"
    assert r_bad["status"] == "error"

    assert sent_vks == [0x27, 0x25, 0x1B, 0x42]
    assert locked == [True]


def test_app_lan_gesture_fast_path_skips_llm(monkeypatch):
    app = KaironAgentApp()
    called_actions = []
    llm_called = []

    async def fake_dispatch(name, arguments, config=None):
        called_actions.append((name, arguments))
        return {"status": "ok", "action": arguments.get("action"), "message": "Sonraki slayta gecildi."}

    async def fail_if_llm(*args, **kwargs):
        llm_called.append(True)
        return ("", "")

    monkeypatch.setattr("kaironagent.app.dispatch_tool", fake_dispatch)
    monkeypatch.setattr(app, "_execute_task", fail_if_llm)

    res1 = asyncio.run(app._handle_lan_command({
        "kind": "gesture",
        "action": "slide_next",
        "delta_ms": 138,
        "nonce": "gst_1",
    }))
    res2 = asyncio.run(app._handle_lan_command({
        "kind": "gesture",
        "action": "slide_next",
        "delta_ms": 138,
        "nonce": "gst_1",
    }))

    assert res1["ok"] is True
    assert res1["action"] == "slide_next"
    assert res2.get("dedup") is True
    assert called_actions == [("presentation_control", {"action": "slide_next"})]
    assert llm_called == []
