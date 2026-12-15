import asyncio
import types
import sys
from kaironagent.app import KaironAgentApp
from kaironagent.config import AppConfig
from kaironagent.tools import dispatch_tool, plan_desktop_icon_layout, tool_arrange_desktop_icons


def _sample_desktop_items():
    # Grid: origin (14, 2), cell (95, 140), workarea (0, 0, 1920, 1020)
    return [
        # Left dense column (x=14, 109, 489)
        {"index": 0, "name": "Bu bilgisayar", "x": 14, "y": 2, "is_folder": False},
        {"index": 1, "name": "LeftFolder", "x": 489, "y": 282, "is_folder": True},
        # Center files (should be ignored for target="folders" AND avoided in layout!)
        {"index": 2, "name": "indir (1)", "x": 774, "y": 422, "is_folder": False},
        # Scattered center folders
        {"index": 3, "name": "FolderA", "x": 679, "y": 2, "is_folder": True},
        {"index": 4, "name": "FolderB", "x": 869, "y": 142, "is_folder": True},
        {"index": 5, "name": "FolderC", "x": 869, "y": 422, "is_folder": True},
        {"index": 6, "name": "FolderD", "x": 964, "y": 2, "is_folder": True},
        {"index": 7, "name": "FolderE", "x": 1154, "y": 2, "is_folder": True},
        # Right column
        {"index": 8, "name": "RightFolder", "x": 1629, "y": 562, "is_folder": True},
    ]


def test_plan_horizontal_center_folders_avoids_occupied_cells():
    items = _sample_desktop_items()
    plan = plan_desktop_icon_layout(
        items=items,
        workarea=(0, 0, 1920, 1020),
        cell_w=95,
        cell_h=140,
        target="folders",
        region="center",
        layout="horizontal",
        position="center",
    )
    assert plan["status"] == "ok"
    moves = plan["moves"]
    moved_names = [m["name"] for m in moves]
    assert moved_names == ["FolderA", "FolderB", "FolderC", "FolderD", "FolderE"]

    # Every folder shares the exact same horizontal row Y, avoiding occupied (774, 422)
    ys = {m["to_y"] for m in moves}
    assert len(ys) == 1
    row_y = next(iter(ys))
    assert row_y != 422 or all(m["to_x"] != 774 for m in moves)

    # Strictly side-by-side at 95px grid steps
    xs = [m["to_x"] for m in moves]
    assert [xs[i + 1] - xs[i] for i in range(len(xs) - 1)] == [95] * (len(xs) - 1)


def test_plan_vertical_and_named_selection():
    items = _sample_desktop_items()
    plan = plan_desktop_icon_layout(
        items=items,
        workarea=(0, 0, 1920, 1020),
        cell_w=95,
        cell_h=140,
        target="folders",
        region="all",
        layout="vertical",
        position="center",
        names=["FolderA", "FolderC", "FolderE"],
    )
    assert plan["status"] == "ok"
    moves = plan["moves"]
    assert [m["name"] for m in moves] == ["FolderA", "FolderE", "FolderC"]
    assert len({m["to_x"] for m in moves}) == 1
    ys = [m["to_y"] for m in moves]
    assert [ys[i + 1] - ys[i] for i in range(len(ys) - 1)] == [140, 140]


def test_tool_arrange_desktop_icons_rejects_autoarrange(monkeypatch):
    monkeypatch.setattr(
        "kaironagent.tools._read_desktop_state",
        lambda: {
            "status": "ok",
            "hwnd": 123,
            "autoarrange": True,
            "snapgrid": True,
            "cell_w": 95,
            "cell_h": 140,
            "workarea": (0, 0, 1920, 1020),
            "items": _sample_desktop_items(),
        },
    )
    res = tool_arrange_desktop_icons(target="folders", region="center", layout="horizontal")
    assert res["status"] == "error"
    assert "otomatik duzenle" in res["message"].lower()


def test_dispatch_arrange_desktop_icons(monkeypatch):
    applied_calls = []
    monkeypatch.setattr(
        "kaironagent.tools._read_desktop_state",
        lambda: {
            "status": "ok",
            "hwnd": 555,
            "autoarrange": False,
            "snapgrid": True,
            "cell_w": 95,
            "cell_h": 140,
            "workarea": (0, 0, 1920, 1020),
            "items": _sample_desktop_items(),
        },
    )

    def fake_apply(hwnd, moves):
        applied_calls.append((hwnd, moves))
        return len(moves)

    monkeypatch.setattr("kaironagent.tools._apply_desktop_icon_moves", fake_apply)

    res = asyncio.run(
        dispatch_tool(
            "arrange_desktop_icons",
            {"target": "folders", "region": "center", "layout": "horizontal", "position": "center"},
        )
    )
    assert res["status"] == "ok"
    assert res["moved_count"] == 5
    assert len(applied_calls) == 1
    assert applied_calls[0][0] == 555


def test_local_fallback_aligns_center_folders_without_hijacking_organize(monkeypatch):
    cfg = AppConfig()
    cfg.groq_api_key = ""
    app = KaironAgentApp(config=cfg)
    dispatched = []

    async def fake_dispatch(name, arguments, config=None):
        dispatched.append((name, arguments))
        return {"status": "ok", "message": f"Mock {name} OK"}

    monkeypatch.setattr("kaironagent.app.dispatch_tool", fake_dispatch)

    speech, _ = asyncio.run(app._execute_task("Masaüstündeki ortada duran klasörleri yan yana hizala"))
    assert dispatched[-1] == (
        "arrange_desktop_icons",
        {"target": "folders", "region": "center", "layout": "horizontal", "position": "center", "sort_by": "visual"},
    )
    assert "Mock arrange_desktop_icons OK" in speech

    asyncio.run(app._execute_task("Masaüstündeki klasörleri alt alta diz"))
    assert dispatched[-1] == (
        "arrange_desktop_icons",
        {"target": "folders", "region": "all", "layout": "vertical", "position": "center", "sort_by": "visual"},
    )

    asyncio.run(app._execute_task("Masaüstünü düzenle"))
    assert dispatched[-1][0] == "organize_files"


def test_groq_tool_use_failed_retries_with_fallback_model(monkeypatch):
    cfg = AppConfig()
    cfg.groq_api_key = "test-key"
    cfg.planner.model = "qwen/qwen3.8-27b"
    app = KaironAgentApp(config=cfg)

    models_called = []
    dispatched = []

    class FakeFn:
        def __init__(self, name, arguments):
            self.name = name
            self.arguments = arguments

    class FakeTC:
        def __init__(self, tc_id, name, arguments):
            self.id = tc_id
            self.function = FakeFn(name, arguments)

    class FakeMsg:
        def __init__(self, content="", tool_calls=None):
            self.content = content
            self.tool_calls = tool_calls

    class FakeChoice:
        def __init__(self, msg):
            self.message = msg

    class FakeResp:
        def __init__(self, msg):
            self.choices = [FakeChoice(msg)]

    class FakeCompletions:
        async def create(self, *, model, messages, tools, tool_choice, max_tokens, temperature):
            models_called.append(model)
            if model == "qwen/qwen3.8-27b":
                raise RuntimeError(
                    "Error code: 400 - {'error': {'message': \"tool call validation failed: "
                    "attempted to call tool 'analyze API' which was not in request.tools\", "
                    "'code': 'tool_use_failed'}}"
                )
            has_tool_reply = any(m.get("role") == "tool" for m in messages if isinstance(m, dict))
            if not has_tool_reply:
                return FakeResp(
                    FakeMsg(
                        content="",
                        tool_calls=[
                            FakeTC(
                                "tc_1",
                                "arrange_desktop_icons",
                                '{"target": "folders", "region": "center", "layout": "horizontal", "position": "center"}',
                            )
                        ],
                    )
                )
            return FakeResp(FakeMsg(content="Ortadaki klasörler yan yana hizalandı."))

    class FakeAsyncGroq:
        def __init__(self, api_key):
            self.chat = types.SimpleNamespace(completions=FakeCompletions())

    fake_groq_mod = types.ModuleType("groq")
    fake_groq_mod.AsyncGroq = FakeAsyncGroq
    monkeypatch.setitem(sys.modules, "groq", fake_groq_mod)

    async def fake_dispatch(name, arguments, config=None):
        dispatched.append((name, arguments))
        return {"status": "ok", "moved_count": 6, "message": "6 klasor yan yana hizalandi."}

    monkeypatch.setattr("kaironagent.app.dispatch_tool", fake_dispatch)

    speech, _ = asyncio.run(app._execute_task("Masaüstündeki ortada duran klasörleri yan yana hizala"))
    assert models_called == [
        "qwen/qwen3.8-27b",
        "openai/gpt-oss-20b",
        "openai/gpt-oss-20b",
    ]
    assert dispatched == [
        (
            "arrange_desktop_icons",
            {"target": "folders", "region": "center", "layout": "horizontal", "position": "center"},
        )
    ]
    assert "yan yana hizalandı" in speech.lower()


def test_plan_split_left_right_and_alpha_sort():
    items = [
        {"index": 0, "name": "Zoom", "x": 14, "y": 2, "is_folder": False, "is_shortcut": True},
        {"index": 1, "name": "Arduino IDE", "x": 109, "y": 2, "is_folder": False, "is_shortcut": True},
        {"index": 2, "name": "StajNotu", "x": 204, "y": 2, "is_folder": False, "is_shortcut": False},
        {"index": 3, "name": "Kairon", "x": 299, "y": 2, "is_folder": True, "is_shortcut": False},
    ]
    plan = plan_desktop_icon_layout(
        items=items,
        workarea=(0, 0, 1920, 1020),
        cell_w=95,
        cell_h=140,
        target="all",
        region="all",
        layout="vertical",
        sort_by="alpha",
        left_target="folders_and_files",
        right_target="shortcuts",
    )
    assert plan["status"] == "ok"
    by_name = {m["name"]: (m["to_x"], m["to_y"]) for m in plan["moves"]}
    # Left group (alpha: Kairon then StajNotu) on col 0 (x=14)
    assert by_name["Kairon"] == (14, 2)
    assert by_name["StajNotu"] == (14, 142)
    # Right group (alpha: Arduino IDE then Zoom) on rightmost col (19 -> 14 + 19*95 = 1819)
    assert by_name["Arduino IDE"] == (1819, 2)
    assert by_name["Zoom"] == (1819, 142)


def test_search_files_and_read_file_by_path(tmp_path, monkeypatch):
    from kaironagent.tools import SAFE_ROOTS, tool_search_files, tool_read_file

    sub = tmp_path / "Okul"
    sub.mkdir()
    doc_file = sub / "Staj_Defteri_2026.txt"
    doc_file.write_text("Hafta 1: ESP32 ve Python otomasyonu test edildi.", encoding="utf-8")

    monkeypatch.setitem(SAFE_ROOTS, "desktop", tmp_path)
    res = tool_search_files("staj defteri", scope="desktop")
    assert res["status"] == "ok"
    assert res["count"] >= 1
    found_path = res["matches"][0]["path"]
    assert found_path.endswith("Staj_Defteri_2026.txt")

    read_res = asyncio.run(dispatch_tool("read_file", {"file_path": found_path}))
    assert read_res["status"] == "ok"
    assert "ESP32 ve Python" in read_res["content"]


def test_local_fallback_split_layout_and_search(monkeypatch):
    cfg = AppConfig()
    cfg.groq_api_key = ""
    app = KaironAgentApp(config=cfg)
    dispatched = []

    async def fake_dispatch(name, arguments, config=None):
        dispatched.append((name, arguments))
        if name == "search_files":
            return {"status": "ok", "count": 1, "matches": [{"name": "staj_defteri.txt", "path": "D:/staj_defteri.txt"}]}
        if name == "read_file":
            return {"status": "ok", "content": "Staj defteri ozet icerigi."}
        return {"status": "ok", "message": "Mock OK"}

    monkeypatch.setattr("kaironagent.app.dispatch_tool", fake_dispatch)

    asyncio.run(
        app._execute_task(
            "Masaüstündeki tüm uygulama kısayollarını sağ tarafa, klasör ve diğer dosyaları sol tarafa hizalı ve düzenli bir şekilde yerleştir."
        )
    )
    assert dispatched[-1][0] == "arrange_desktop_icons"
    assert dispatched[-1][1]["left_target"] == "folders_and_files"
    assert dispatched[-1][1]["right_target"] == "shortcuts"

    speech, _ = asyncio.run(
        app._execute_task('Masaüstü ve tüm sürücülerde "staj defteri" adlı dosyayı ara, bulduğun dosyanın içeriğini oku ve özetle.')
    )
    assert dispatched[-2] == ("search_files", {"query": "staj defteri", "scope": "all_drives"})
    assert dispatched[-1] == ("read_file", {"file_path": "D:/staj_defteri.txt"})
    assert "Staj defteri ozet icerigi" in speech

