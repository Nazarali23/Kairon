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


def test_sendinput_struct_size_and_flags():
    import ctypes
    import sys

    cls, inp = tools._build_sendinput_kb_struct(0x27, 0x4D, 0x0001)
    expected_size = 40 if sys.maxsize > 2**32 else 28
    assert ctypes.sizeof(cls) == expected_size
    assert inp.type == 1
    assert inp.u.ki.wVk == 0x27
    assert inp.u.ki.wScan == 0x4D
    assert inp.u.ki.dwFlags == 0x0001


def test_powerpoint_com_helper_handles_unknown_vk_safely():
    assert tools._try_powerpoint_com_nt(0x41) is False


def test_realtime_pc_cmd_cross_network_gesture_and_owner_filter(monkeypatch):
    app = KaironAgentApp()
    app.owner_id = "user-a-1234"
    handled = []

    async def fake_handle(data):
        handled.append(data)
        return {"ok": True}

    monkeypatch.setattr(app, "_handle_lan_command", fake_handle)

    async def run_cases():
        # Mismatched owner should be ignored
        await app._on_realtime_broadcast("pc_cmd", {
            "kind": "gesture",
            "action": "slide_next",
            "owner_id": "other-user-9999",
            "nonce": "gst_bad",
        })
        await asyncio.sleep(0.02)
        assert handled == []

        # Matching owner should run
        await app._on_realtime_broadcast("pc_cmd", {
            "kind": "gesture",
            "action": "slide_next",
            "owner_id": "user-a-1234",
            "nonce": "gst_good",
        })
        await asyncio.sleep(0.02)
        assert len(handled) == 1
        assert handled[0]["action"] == "slide_next"

    asyncio.run(run_cases())


def test_effective_slide_vk_for_pdf_window(monkeypatch):
    import sys, types

    fake_win32 = types.SimpleNamespace(
        GetForegroundWindow=lambda: 1234,
        GetClassName=lambda hwnd: "Chrome_WidgetWin_1",
        GetWindowText=lambda hwnd: "Sunum.pdf - Microsoft Edge",
    )
    monkeypatch.setitem(sys.modules, "win32gui", fake_win32)
    assert tools._effective_slide_vk_nt(0x27) == 0x22
    assert tools._effective_slide_vk_nt(0x25) == 0x21
