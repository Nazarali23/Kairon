"""
KaironAgent Otonom Araclar (Tools) Modulu
- Guvenli dosya ve dizin yonetimi (Desktop, Downloads, Documents).
- Gercek dosya olusturma, listeleme, okuma, silme ve organize etme.
- Word (.docx) olusturma ve duzenleme (python-docx).
- Belge donusturme (PDF -> Word/Text, Text -> Word).
- Ekran goruntusu alma, Windows Media OCR ve durum analizi.
- Ucretsiz Telegram Bot entegrasyonu (fotograf/mesaj gonderimi).
- Groq / LLM Tool Calling semalari ve yurutucu fonksiyonlar.
"""

import os
import re
import io
import sys
import time
import ctypes
import shutil
import tempfile
import subprocess
import webbrowser
from pathlib import Path
from typing import Dict, Any, List, Optional

import httpx
import pypdf
import docx
import winocr
from PIL import Image, ImageGrab

# Izinli Guvenli Kok Dizinler
SAFE_ROOTS = {
    "desktop": Path.home() / "Desktop",
    "downloads": Path.home() / "Downloads",
    "documents": Path.home() / "Documents",
}

# OneDrive Desktop Kontrolu
if not SAFE_ROOTS["desktop"].exists():
    od_desktop = Path.home() / "OneDrive" / "Desktop"
    if od_desktop.exists():
        SAFE_ROOTS["desktop"] = od_desktop


def resolve_folder(folder_key: str = "desktop") -> Path:
    """Gelen klasor adini temizler ve guvenli kok dizine esler."""
    if not folder_key:
        return SAFE_ROOTS["desktop"]

    # Gorunmez karakterleri (\u200b-\u200f, \ufeff) ve bosluklari temizle
    clean = re.sub(r'[\u200b-\u200f\ufeff\s]', '', str(folder_key)).lower()

    if any(w in clean for w in ["down", "indir", "yükle", "yukle"]):
        return SAFE_ROOTS["downloads"]
    elif any(w in clean for w in ["doc", "belge", "doküman", "dokuman"]):
        return SAFE_ROOTS["documents"]
    elif any(w in clean for w in ["desk", "masa", "masaüstü", "masaustu"]):
        return SAFE_ROOTS["desktop"]
    return SAFE_ROOTS["desktop"]


def resolve_safe_path(folder_key: str, filename: str) -> Path:
    folder = resolve_folder(folder_key)
    clean_name = os.path.basename(filename.strip())
    target = folder / clean_name
    # Guvenlik Kontrolu (Path Traversal Onleme)
    try:
        resolved = target.resolve()
        if not str(resolved).startswith(str(folder.resolve())):
            raise ValueError(f"Guvenlik engeli: Dizin disina cikilamaz: {filename}")
        return resolved
    except Exception:
        return target


# ==========================================
# ARAC UYGULAMALARI (Tool Implementations)
# ==========================================

def _fold_tr(text: str) -> str:
    """Turkce karakterleri ASCII karsiliklarina cevirir ve kucuk harfe indirger."""
    tr_map = str.maketrans("çğıöşüÇĞİÖŞÜ", "cgiosuCGIOSU")
    return (text or "").translate(tr_map).lower().strip()


def _is_safe_readable_path(target_path: Path) -> bool:
    """Okunacak dosya yolunun guvenli ve erisilebilir bir belge olup olmadigini dogrular."""
    try:
        resolved = target_path.resolve()
        if not resolved.exists() or not resolved.is_file():
            return False
        s_low = str(resolved).lower()
        blocked_parts = ("\\windows\\", "\\system32\\", "\\programdata\\microsoft\\", "\\.git\\objects\\")
        if any(bp in s_low for bp in blocked_parts):
            return False
        if resolved.suffix.lower() in (".key", ".pem", ".pfx", ".kdbx"):
            return False
        if resolved.name.lower() in ("secrets.h", ".env", "config.toml"):
            return False
        return True
    except Exception:
        return False


def _search_windows_index(tokens: List[str], ext: str, limit: int = 12) -> List[Path]:
    """Windows Search Index (SystemIndex) uzerinden milisaniyeler icinde hizli arama dener."""
    if sys.platform != "win32" or not tokens:
        return []
    found: List[Path] = []
    try:
        import pythoncom
        import win32com.client

        pythoncom.CoInitialize()
        conn = win32com.client.Dispatch("ADODB.Connection")
        conn.Open("Provider=Search.CollatorDSO;Extended Properties='Application=Windows';")
        conds = []
        for tok in tokens[:4]:
            safe_tok = tok.replace("'", "''")
            conds.append(f"System.ItemNameDisplay LIKE '%{safe_tok}%'")
        if ext and ext not in ("*", "all", "hepsi"):
            safe_ext = ext.lstrip(".").replace("'", "''")
            conds.append(f"System.FileExtension = '.{safe_ext}'")
        where_sql = " AND ".join(conds)
        sql = f"SELECT TOP {int(limit)} System.ItemPathDisplay FROM SystemIndex WHERE {where_sql}"
        rs, _ = conn.Execute(sql)
        while not rs.EOF:
            val = rs.Fields.Item(0).Value
            if val:
                p = Path(str(val))
                if p.is_file():
                    found.append(p)
            rs.MoveNext()
        rs.Close()
        conn.Close()
    except Exception:
        pass
    finally:
        try:
            import pythoncom
            pythoncom.CoUninitialize()
        except Exception:
            pass
    return found


def tool_search_files(
    query: str,
    scope: str = "all_drives",
    extension: str = "*",
    max_results: int = 12,
) -> Dict[str, Any]:
    """Masaustu, kullanici klasorleri ve tum suruculerde (C:, D:, E: vb.) dosya arar."""
    q_raw = (query or "").strip()
    if not q_raw:
        return {"status": "error", "message": "Arama kelimesi belirtilmedi."}

    ext = (extension or "*").strip().lower().lstrip(".")
    # "staj defteri" gibi sorgularda gereksiz dolgu eklerini temizle
    stop_tokens = {"adli", "adlı", "isimli", "dosya", "dosyasi", "dosyası", "belge", "belgesi"}
    raw_tokens = [t for t in re.split(r"[\s_\-\.\"'/\\]+", _fold_tr(q_raw)) if len(t) >= 2]
    tokens = [t for t in raw_tokens if t not in stop_tokens] or raw_tokens
    if not tokens:
        return {"status": "error", "message": "Gecerli arama terimi bulunamadi."}

    sc = _fold_tr(scope or "all_drives")
    limit = max(1, min(30, int(max_results or 12)))
    started = time.monotonic()

    roots: List[Path] = []
    seen_roots: set = set()

    def _add_root(p: Path) -> None:
        try:
            if p.exists() and p.is_dir():
                rp = str(p.resolve()).casefold()
                if rp not in seen_roots:
                    seen_roots.add(rp)
                    roots.append(p)
        except Exception:
            pass

    if sc in ("desktop", "masaustu"):
        _add_root(SAFE_ROOTS["desktop"])
    elif sc in ("downloads", "indirilenler"):
        _add_root(SAFE_ROOTS["downloads"])
    elif sc in ("documents", "belgeler"):
        _add_root(SAFE_ROOTS["documents"])
    else:
        for k in ("desktop", "documents", "downloads"):
            _add_root(SAFE_ROOTS[k])
        od = Path.home() / "OneDrive"
        if od.exists():
            for sub in ("Desktop", "Documents", "Masaüstü", "Belgeler"):
                _add_root(od / sub)
        if sc in ("all_drives", "all", "tumu", "drives", "bilgisayar") and sys.platform == "win32":
            bitmask = ctypes.windll.kernel32.GetLogicalDrives()
            for idx in range(26):
                if bitmask & (1 << idx):
                    drv = f"{chr(65 + idx)}:\\"
                    dtype = ctypes.windll.kernel32.GetDriveTypeW(drv)
                    # DRIVE_FIXED (3) ve DRIVE_REMOVABLE (2)
                    if dtype in (2, 3):
                        _add_root(Path(drv))

    skip_dirs = {
        "$recycle.bin", "system volume information", "windows", "program files",
        "program files (x86)", "programdata", "appdata", "recovery", "msocache",
        "perflogs", ".git", "node_modules", ".venv", "venv", "__pycache__",
        ".gradle", ".pub-cache", ".dart_tool", "arduino15",
    }

    matches: List[Dict[str, Any]] = []
    seen_files: set = set()

    def _record_match(fpath: Path, score: int) -> None:
        try:
            key = str(fpath.resolve()).casefold()
            if key in seen_files:
                return
            if ext not in ("*", "all", "hepsi", "") and fpath.suffix.lower().lstrip(".") != ext:
                return
            seen_files.add(key)
            st = fpath.stat()
            matches.append({
                "name": fpath.name,
                "path": str(fpath),
                "size_kb": round(st.st_size / 1024.0, 1),
                "ext": fpath.suffix.lower(),
                "score": score,
                "mtime": st.st_mtime,
            })
        except Exception:
            pass

    def _score_name(name_fold: str) -> int:
        if all(t in name_fold for t in tokens):
            joined = " ".join(tokens)
            return 3 if joined in name_fold else 2
        return 0

    # 1) Windows Search Index hizli tarama
    if sc in ("all_drives", "all", "tumu", "drives", "user"):
        for p in _search_windows_index(tokens, ext, limit=limit):
            if _is_safe_readable_path(p):
                sc_val = _score_name(_fold_tr(p.name)) or 1
                _record_match(p, sc_val)

    # 2) Once kullanici kokleri (Desktop/Documents/Downloads/OneDrive), yetmezse sabit suruculer
    user_roots = [r for r in roots if str(r).casefold().startswith(str(Path.home()).casefold())]
    drive_roots = [r for r in roots if r not in user_roots]

    def _scan_roots(scan_list: List[Path], budget_s: float, target_hits: int) -> None:
        queue: List[tuple] = [(r, 0) for r in scan_list]
        t0 = time.monotonic()
        max_depth = 6
        while queue and len(matches) < target_hits and (time.monotonic() - t0) < budget_s:
            cur_dir, depth = queue.pop(0)
            try:
                with os.scandir(cur_dir) as it:
                    for entry in it:
                        name = entry.name
                        if name.startswith("~$") or name.lower() in ("desktop.ini", "thumbs.db"):
                            continue
                        try:
                            if entry.is_dir(follow_symlinks=False):
                                if depth < max_depth and name.lower() not in skip_dirs and not name.startswith("."):
                                    queue.append((Path(entry.path), depth + 1))
                            elif entry.is_file(follow_symlinks=False):
                                sc_val = _score_name(_fold_tr(name))
                                if sc_val > 0:
                                    p = Path(entry.path)
                                    if _is_safe_readable_path(p):
                                        _record_match(p, sc_val)
                        except Exception:
                            continue
            except Exception:
                continue

    if user_roots:
        _scan_roots(user_roots, budget_s=0.8, target_hits=limit)
    if drive_roots and len(matches) < min(limit, 5):
        _scan_roots(drive_roots, budget_s=1.4, target_hits=limit)

    matches.sort(key=lambda m: (-m["score"], -m["mtime"]))
    top = matches[:limit]
    elapsed_ms = int((time.monotonic() - started) * 1000)

    if not top:
        return {
            "status": "ok",
            "query": q_raw,
            "count": 0,
            "elapsed_ms": elapsed_ms,
            "matches": [],
            "message": f"'{q_raw}' icin masaustu ve suruculerde eslesen dosya bulunamadi.",
        }

    for m in top:
        m.pop("score", None)
        m.pop("mtime", None)
    return {
        "status": "ok",
        "query": q_raw,
        "count": len(top),
        "elapsed_ms": elapsed_ms,
        "matches": top,
        "message": f"'{q_raw}' icin {len(top)} dosya bulundu ({elapsed_ms} ms): {top[0]['path']}",
    }


def tool_list_files(folder: str = "desktop", extension: str = "*") -> Dict[str, Any]:
    """Masaustu veya klasordeki dosyalari listeler ve sayar."""
    target_dir = resolve_folder(folder)
    if not target_dir.exists():
        return {"status": "error", "message": f"Klasor bulunamadi: {target_dir}"}

    ext = (extension or "*").strip().lower()
    if ext.startswith("."):
        ext = ext[1:]

    files = []
    folders = []
    for item in target_dir.iterdir():
        if item.name.startswith("~$") or item.name.lower() in ("desktop.ini", "thumbs.db"):
            continue
        if item.is_dir():
            folders.append(item.name)
        elif item.is_file():
            if ext == "*" or ext == "all" or ext == "hepsi":
                files.append(item.name)
            else:
                if item.suffix.lower().lstrip(".") == ext:
                    files.append(item.name)

    files_sample = files[:35]
    return {
        "status": "ok",
        "folder": str(target_dir),
        "filter": extension,
        "total_count": len(files),
        "files_sample": files_sample,
        "note": f"Toplam {len(files)} dosya var. İlk {len(files_sample)} dosya listelendi." if len(files) > 35 else "Tüm dosyalar listelendi.",
        "subfolders_count": len(folders)
    }


def tool_create_file(filename: str, content: str = "", folder: str = "desktop") -> Dict[str, Any]:
    """Masaustunde veya izinli klasorde yeni bir metin dosyasi olusturur."""
    if not filename:
        return {"status": "error", "message": "Dosya adi belirtilmedi."}

    if "." not in filename:
        filename = f"{filename}.txt"

    target_path = resolve_safe_path(folder, filename)
    target_path.parent.mkdir(parents=True, exist_ok=True)

    try:
        target_path.write_text(content, encoding="utf-8")
        size = target_path.stat().st_size
        return {
            "status": "ok",
            "message": f"'{target_path.name}' dosyasi basariyla olusturuldu.",
            "path": str(target_path),
            "size_bytes": size
        }
    except Exception as e:
        return {"status": "error", "message": f"Dosya olusturulurken hata: {e}"}


def tool_create_folder(folder_name: str, parent_folder: str = "desktop") -> Dict[str, Any]:
    """Yeni bir klasor olusturur."""
    if not folder_name:
        return {"status": "error", "message": "Klasor adi belirtilmedi."}

    target_dir = resolve_safe_path(parent_folder, folder_name)
    try:
        target_dir.mkdir(parents=True, exist_ok=True)
        return {
            "status": "ok",
            "message": f"'{target_dir.name}' klasoru basariyla olusturuldu.",
            "path": str(target_dir)
        }
    except Exception as e:
        return {"status": "error", "message": f"Klasor olusturulamadi: {e}"}


def tool_delete_file(filename: str, folder: str = "desktop") -> Dict[str, Any]:
    """Belirtilen dosyayi guvenli sekilde siler."""
    if not filename:
        return {"status": "error", "message": "Silinecek dosya adi belirtilmedi."}

    target_path = resolve_safe_path(folder, filename)
    if not target_path.exists():
        parent = target_path.parent
        match = None
        for f in parent.iterdir():
            if f.is_file() and f.name.lower() == target_path.name.lower():
                match = f
                break
        if match:
            target_path = match
        else:
            return {"status": "error", "message": f"'{filename}' dosyasi {folder} konumunda bulunamadi."}

    try:
        target_path.unlink()
        return {
            "status": "ok",
            "message": f"'{target_path.name}' dosyasi basariyla silindi.",
            "deleted_file": target_path.name
        }
    except Exception as e:
        return {"status": "error", "message": f"Dosya silinirken hata olustu: {e}"}


def tool_read_file(filename: str = "", folder: str = "desktop", max_chars: int = 3000, file_path: str = "") -> Dict[str, Any]:
    """Metin, Word (.docx) veya PDF belgesinin icerigini okur. Tam dosya yolu (file_path) veya klasor+dosya adi alir."""
    raw_fp = (file_path or "").strip()
    if not raw_fp and filename and (os.path.isabs(filename.strip()) or ":" in filename or "\\" in filename or "/" in filename):
        raw_fp = filename.strip()

    if raw_fp:
        candidate = Path(raw_fp)
        if not _is_safe_readable_path(candidate):
            return {"status": "error", "message": f"Dosya bulunamadi veya erisim izinli degil: '{raw_fp}'"}
        target_path = candidate.resolve()
    else:
        target_path = resolve_safe_path(folder, filename)
        if not target_path.exists():
            parent = target_path.parent
            if parent.exists():
                for f in parent.iterdir():
                    if f.is_file() and f.name.lower() == target_path.name.lower():
                        target_path = f
                        break

    if not target_path.exists():
        return {"status": "error", "message": f"'{filename or raw_fp}' bulunamadi."}

    ext = target_path.suffix.lower()
    try:
        if ext == ".pdf":
            reader = pypdf.PdfReader(str(target_path))
            text_parts = []
            for i, page in enumerate(reader.pages[:8]):
                t = page.extract_text()
                if t:
                    text_parts.append(f"--- Sayfa {i+1} ---\n{t.strip()}")
            full_text = "\n\n".join(text_parts)[:max_chars]
            return {
                "status": "ok",
                "filename": target_path.name,
                "type": "pdf",
                "pages_read": len(reader.pages),
                "content": full_text or "(PDF metin icermiyor veya taranmis resim)"
            }
        elif ext in (".docx", ".doc"):
            doc = docx.Document(str(target_path))
            text_lines = [p.text for p in doc.paragraphs if p.text.strip()]
            return {
                "status": "ok",
                "filename": target_path.name,
                "type": "docx",
                "paragraphs_count": len(text_lines),
                "content": "\n".join(text_lines)[:max_chars]
            }
        else:
            text = target_path.read_text(encoding="utf-8", errors="ignore")[:max_chars]
            return {
                "status": "ok",
                "filename": target_path.name,
                "type": "text",
                "content": text
            }
    except Exception as e:
        return {"status": "error", "message": f"Dosya okunamadi: {e}"}


def tool_create_or_edit_word(filename: str, title: str = "", content: str = "", folder: str = "desktop") -> Dict[str, Any]:
    """Word (.docx) belgesi olusturur veya mevcut belgeye yeni metin ekler."""
    if not filename.lower().endswith(".docx"):
        filename = f"{filename}.docx"

    target_path = resolve_safe_path(folder, filename)
    try:
        if target_path.exists():
            doc = docx.Document(str(target_path))
        else:
            doc = docx.Document()
            if title:
                doc.add_heading(title, level=0)

        if content:
            for p in content.split("\n"):
                clean_p = p.strip()
                if clean_p.startswith(("# ", "## ")):
                    doc.add_heading(clean_p.lstrip("# "), level=1)
                elif clean_p.startswith(("- ", "* ")):
                    doc.add_paragraph(clean_p.lstrip("-* "), style='List Bullet')
                elif clean_p:
                    doc.add_paragraph(clean_p)

        doc.save(str(target_path))
        return {
            "status": "ok",
            "message": f"'{target_path.name}' Word belgesi basariyla olusturuldu / guncellendi.",
            "path": str(target_path)
        }
    except Exception as e:
        return {"status": "error", "message": f"Word belgesi islenirken hata: {e}"}


def tool_convert_document(filename: str, target_format: str = "docx", folder: str = "desktop") -> Dict[str, Any]:
    """PDF, Word ve Metin belgeleri arasinda donusum yapar."""
    target_path = resolve_safe_path(folder, filename)
    if not target_path.exists():
        return {"status": "error", "message": f"Kaynak dosya bulunamadi: {filename}"}

    ext = target_path.suffix.lower()
    tgt = target_format.lower().lstrip(".")
    out_name = f"{target_path.stem}.{tgt}"
    out_path = target_path.parent / out_name

    try:
        if ext == ".pdf" and tgt in ("docx", "doc"):
            reader = pypdf.PdfReader(str(target_path))
            doc = docx.Document()
            doc.add_heading(f"{target_path.stem} (PDF Donusumu)", level=0)
            for i, page in enumerate(reader.pages):
                text = page.extract_text()
                if text:
                    doc.add_heading(f"Sayfa {i+1}", level=2)
                    doc.add_paragraph(text)
            doc.save(str(out_path))
            return {"status": "ok", "message": f"PDF basariyla Word belgesine donusturuldu: '{out_path.name}'", "path": str(out_path)}

        elif ext == ".pdf" and tgt == "txt":
            reader = pypdf.PdfReader(str(target_path))
            all_text = [p.extract_text() or "" for p in reader.pages]
            out_path.write_text("\n\n".join(all_text), encoding="utf-8")
            return {"status": "ok", "message": f"PDF metin dosyasina donusturuldu: '{out_path.name}'", "path": str(out_path)}

        elif ext in (".txt", ".md") and tgt in ("docx", "doc"):
            content = target_path.read_text(encoding="utf-8", errors="ignore")
            doc = docx.Document()
            doc.add_heading(target_path.stem, level=0)
            for line in content.split("\n"):
                if line.strip():
                    doc.add_paragraph(line)
            doc.save(str(out_path))
            return {"status": "ok", "message": f"Metin dosyasi Word belgesine donusturuldu: '{out_path.name}'", "path": str(out_path)}

        return {"status": "error", "message": f"{ext} formatindan {tgt} formatina donusum desteklenmiyor."}
    except Exception as e:
        return {"status": "error", "message": f"Donusum hatasi: {e}"}


def tool_capture_screen(save_filename: str = "Ekran_Goruntusu.png", folder: str = "desktop") -> Dict[str, Any]:
    """Masaustunun anlik ekran goruntusunu alir ve kaydeder."""
    target_path = resolve_safe_path(folder, save_filename)
    try:
        img = None
        try:
            img = ImageGrab.grab(all_screens=True)
        except Exception:
            pass

        if img is None:
            # PowerShell .NET yedek ekran yakalama
            ps_code = f"""
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
$b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
$bmp = New-Object System.Drawing.Bitmap $b.Width, $b.Height
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.CopyFromScreen($b.Location, [System.Drawing.Point]::Empty, $b.Size)
$bmp.Save('{str(target_path)}', [System.Drawing.Imaging.ImageFormat]::Png)
$g.Dispose()
$bmp.Dispose()
"""
            subprocess.run(["powershell", "-NoProfile", "-Command", ps_code], capture_output=True, timeout=10)

        if img is not None:
            img.save(str(target_path))

        if target_path.exists() and target_path.stat().st_size > 0:
            return {
                "status": "ok",
                "message": f"Ekran goruntusu basariyla alindi: '{target_path.name}'",
                "path": str(target_path),
                "size_bytes": target_path.stat().st_size
            }
        else:
            return {"status": "error", "message": "Ekran yakalanamadi (Goruntu servisi yanit vermedi)."}
    except Exception as e:
        return {"status": "error", "message": f"Ekran goruntusu alma hatasi: {e}"}


async def tool_analyze_screen(custom_question: str = "", send_telegram: bool = False, bot_token: str = "", chat_id: str = "", proxy: str = "") -> Dict[str, Any]:
    """
    Ekran goruntusu alir, Windows Media OCR ile tum metinleri tarar ve yapay zeka ile durumu ozetler.
    Ornek: 'AI IDE'de komut bitti mi?', 'Derleme tamamlandi mi?'
    """
    temp_img_path = Path(tempfile.gettempdir()) / "kairon_screen_temp.png"
    try:
        img_grab = ImageGrab.grab(all_screens=True)
        img_grab.save(str(temp_img_path))
    except Exception:
        ps_code = (
            "Add-Type -AssemblyName System.Windows.Forms,System.Drawing; "
            "$b=[System.Windows.Forms.Screen]::PrimaryScreen.Bounds; "
            "$bmp=New-Object System.Drawing.Bitmap $b.Width,$b.Height; "
            "$g=[System.Drawing.Graphics]::FromImage($bmp); "
            "$g.CopyFromScreen($b.Location,[System.Drawing.Point]::Empty,$b.Size); "
            f"$bmp.Save('{str(temp_img_path)}',[System.Drawing.Imaging.ImageFormat]::Png); "
            "$g.Dispose(); $bmp.Dispose()"
        )
        subprocess.run(["powershell", "-NoProfile", "-Command", ps_code], capture_output=True, timeout=10)

    ocr_text = ""
    if temp_img_path.exists():
        try:
            img = Image.open(str(temp_img_path))
            ocr_res = await winocr.recognize_pil(img)
            ocr_text = ocr_res.text.strip()
        except Exception as e:
            ocr_text = f"(OCR calistirilamadi: {e})"

    # Telegram gonderimi istendiyse
    telegram_status = ""
    if send_telegram:
        tg_res = await tool_send_telegram(
            photo_path=str(temp_img_path),
            message=f"Kairon Ekran Goruntusu\nDurum: {custom_question or 'Anlik Ekran'}",
            bot_token=bot_token,
            chat_id=chat_id,
            proxy=proxy
        )
        telegram_status = tg_res.get("message", "")

    return {
        "status": "ok",
        "question": custom_question,
        "ocr_text_length": len(ocr_text),
        "ocr_text": ocr_text[:3500],
        "image_path": str(temp_img_path),
        "telegram_status": telegram_status
    }


async def tool_send_telegram(
    file_path: Optional[str] = None,
    photo_path: Optional[str] = None, 
    message: str = "", 
    bot_token: str = "", 
    chat_id: str = "",
    proxy: str = ""
) -> Dict[str, Any]:
    """Telegram uzerinden kullaniciya anlik ucretsiz mesaj, dosya (PDF, Word, TXT vb.) veya fotograf gonderir."""
    token = bot_token.strip()
    chat = chat_id.strip()

    if not token or not chat:
        return {
            "status": "info",
            "message": "Telegram Bot Token veya Chat ID tanimli degil. (config.toml altinda [telegram] bolumune ekleyebilirsiniz)."
        }

    # Hedef dosya tespiti (file_path veya photo_path)
    target_path = None
    candidate = file_path or photo_path
    if candidate:
        p = Path(candidate)
        if p.exists() and p.is_file():
            target_path = p
        else:
            c_name = p.name.lower()
            for r in SAFE_ROOTS.values():
                if not r.exists():
                    continue
                for f in r.iterdir():
                    if f.is_file() and f.name.lower() == c_name:
                        target_path = f
                        break
                if target_path:
                    break

    client_kwargs: Dict[str, Any] = {
        "timeout": 30.0,
        "headers": {"User-Agent": "Mozilla/5.0"}
    }
    if proxy and proxy.strip():
        client_kwargs["proxy"] = proxy.strip()

    try:
        async with httpx.AsyncClient(**client_kwargs) as client:
            if target_path and target_path.exists():
                ext = target_path.suffix.lower()
                caption_text = (message or f"{target_path.name}")[:1024]

                if ext in [".png", ".jpg", ".jpeg"] and (photo_path or "foto" in (message or "").lower()):
                    url = f"https://api.telegram.org/bot{token}/sendPhoto"
                    with open(target_path, "rb") as f:
                        files = {"photo": (target_path.name, f)}
                        data = {"chat_id": chat, "caption": caption_text}
                        resp = await client.post(url, data=data, files=files)
                else:
                    # PDF, Word (.docx), TXT, vb. belgeleri dosya (sendDocument) olarak gonder
                    url = f"https://api.telegram.org/bot{token}/sendDocument"
                    with open(target_path, "rb") as f:
                        files = {"document": (target_path.name, f)}
                        data = {"chat_id": chat, "caption": caption_text}
                        resp = await client.post(url, data=data, files=files)

                if resp.status_code == 200:
                    return {"status": "ok", "message": f"'{target_path.name}' dosyası Telegram üzerinden başarıyla gönderildi."}
            else:
                url = f"https://api.telegram.org/bot{token}/sendMessage"
                resp = await client.post(url, json={"chat_id": chat, "text": message or "Kairon Bildirimi"})

            if resp.status_code == 200:
                return {"status": "ok", "message": "Telegram bildirimi basariyla gonderildi."}
            elif resp.status_code == 502:
                return {
                    "status": "error",
                    "message": "Telegram sunucusu gecici olarak 502 Bad Gateway dondurdu. Telegram DC senkronizasyonu bekleniyor veya gecici bir Telegram sorunu var."
                }
            elif resp.status_code == 403:
                return {
                    "status": "error",
                    "message": "Telegram 403: Bot kullanici tarafindan baslatilmamis. Lutfen Telegram uygulamasindan botunuza gidip 'BASLAT' (/start) butonuna basin."
                }
            else:
                return {"status": "error", "message": f"Telegram API hatasi ({resp.status_code}): {resp.text}"}
    except httpx.TimeoutException:
        return {
            "status": "error",
            "message": "Telegram baglanti zaman asimi: Telegram API sunucusu zamaninda yanit vermedi."
        }
    except Exception as e:
        err_msg = str(e).strip() or type(e).__name__
        return {"status": "error", "message": f"Telegram iletisim hatasi: {err_msg}"}


def tool_organize_files(pattern: str = "pdf", target_folder: str = "PDF_Belgeleri", folder: str = "desktop") -> Dict[str, Any]:
    """Dosyalari kategorilerine veya belirtilen klasore tasir."""
    root = resolve_folder(folder)
    pat = (pattern or "").lower()

    if pat in ("all", "organize_all", "hepsi", "duzenle", "düzenle", "toparla"):
        categories = {
            "PDF_Belgeleri": [".pdf"],
            "Gorseller": [".png", ".jpg", ".jpeg", ".gif", ".webp", ".bmp"],
            "Dokumanlar": [".docx", ".doc", ".txt", ".xlsx", ".xls", ".pptx", ".ppt"],
            "Arsivler": [".zip", ".rar", ".7z", ".tar", ".gz"]
        }
        all_files = [f for f in root.iterdir() if f.is_file() and not f.name.startswith((".", "~$")) and f.name.lower() != "desktop.ini"]
        moved = []
        for f in all_files:
            dest_cat = None
            for cat_name, exts in categories.items():
                if f.suffix.lower() in exts:
                    dest_cat = cat_name
                    break
            if dest_cat:
                cat_dir = root / dest_cat
                cat_dir.mkdir(exist_ok=True)
                dest = cat_dir / f.name
                c = 2
                while dest.exists():
                    dest = cat_dir / f"{f.stem} ({c}){f.suffix}"
                    c += 1
                try:
                    shutil.move(str(f), str(dest))
                    moved.append(f"{f.name} -> {dest_cat}")
                except Exception:
                    pass

        return {
            "status": "ok",
            "message": f"Toplam {len(moved)} adet dosya kategorilerine ayrilarak duzenlendi.",
            "moved_count": len(moved),
            "details": moved
        }
    else:
        target_dir = root / target_folder
        target_dir.mkdir(exist_ok=True)
        ext = pat.lstrip(".")
        files_to_move = [f for f in root.iterdir() if f.is_file() and f.suffix.lower().lstrip(".") == ext]
        moved = []
        for f in files_to_move:
            dest = target_dir / f.name
            c = 2
            while dest.exists():
                dest = target_dir / f"{f.stem} ({c}){f.suffix}"
                c += 1
            try:
                shutil.move(str(f), str(dest))
                moved.append(f.name)
            except Exception:
                pass

        return {
            "status": "ok",
            "message": f"{len(moved)} adet dosya '{target_folder}' klasorune tasindi.",
            "moved_count": len(moved),
            "details": moved
        }


def _bring_window_to_front_nt(hwnd: int) -> bool:
    """Windows odak kilidini (AttachThreadInput) asarak pencereyi one getirir."""
    import ctypes
    import win32gui
    import win32con
    import win32process

    user32 = ctypes.windll.user32
    kernel32 = ctypes.windll.kernel32
    fg = win32gui.GetForegroundWindow()
    if fg == hwnd:
        return True

    fg_tid = win32process.GetWindowThreadProcessId(fg)[0] if fg else 0
    tgt_tid = win32process.GetWindowThreadProcessId(hwnd)[0]
    cur_tid = kernel32.GetCurrentThreadId()

    attached_fg = False
    attached_tgt = False
    try:
        if fg_tid and fg_tid != cur_tid:
            attached_fg = bool(user32.AttachThreadInput(cur_tid, fg_tid, True))
        if tgt_tid and tgt_tid != cur_tid and tgt_tid != fg_tid:
            attached_tgt = bool(user32.AttachThreadInput(cur_tid, tgt_tid, True))

        if win32gui.IsIconic(hwnd):
            win32gui.ShowWindow(hwnd, win32con.SW_RESTORE)
        else:
            win32gui.ShowWindow(hwnd, win32con.SW_SHOW)
        try:
            win32gui.BringWindowToTop(hwnd)
        except Exception:
            pass
        try:
            # Windows ForegroundLock'u yumusakca asmak icin gerekirse kisa ALT dokunusu uygula
            user32.keybd_event(0x12, 0, 0, 0)  # VK_MENU down
            user32.keybd_event(0x12, 0, 2, 0)  # VK_MENU up
        except Exception:
            pass
        win32gui.SetForegroundWindow(hwnd)
        time.sleep(0.055)
        return True
    finally:
        if attached_tgt:
            user32.AttachThreadInput(cur_tid, tgt_tid, False)
        if attached_fg:
            user32.AttachThreadInput(cur_tid, fg_tid, False)


def _focus_slideshow_window() -> bool:
    """Aktif sunum penceresini (PowerPoint, Canva, Google Slides, PDF vb.) one getirir."""
    if os.name != "nt":
        return False
    try:
        import win32gui

        fg = win32gui.GetForegroundWindow()
        fg_cls = (win32gui.GetClassName(fg) or "") if fg else ""
        fg_title = (win32gui.GetWindowText(fg) or "").lower() if fg else ""

        if fg_cls == "screenClass":
            return True

        slideshow_hwnds: list[int] = []
        edit_ppt_hwnds: list[int] = []
        web_pres_hwnds: list[int] = []

        def _cb(hwnd, _):
            if not win32gui.IsWindowVisible(hwnd):
                return True
            cls = win32gui.GetClassName(hwnd) or ""
            title = (win32gui.GetWindowText(hwnd) or "").lower()
            if not title and cls != "screenClass":
                return True
            if cls == "screenClass" or (
                "powerpoint" in title and ("slide show" in title or "slayt" in title or "presenter" in title or "sunucu" in title)
            ):
                slideshow_hwnds.append(hwnd)
            elif cls == "PPTFrameClass" or "powerpoint" in title or ".pptx" in title or "impress" in title:
                edit_ppt_hwnds.append(hwnd)
            elif any(k in title for k in (
                "canva", "google slides", "slayt", "sunum", "sunu",
                "presentation", ".pdf", "acrobat", "foxit", "sumatra", "wps", "prezi"
            )):
                web_pres_hwnds.append(hwnd)
            return True

        try:
            win32gui.EnumWindows(_cb, None)
        except Exception:
            pass

        if slideshow_hwnds:
            return _bring_window_to_front_nt(slideshow_hwnds[0])

        is_shell_or_ide = (
            not fg
            or fg_cls in ("Progman", "WorkerW", "Shell_TrayWnd", "ConsoleWindowClass", "CASCADIA_HOSTING_WINDOW_CLASS")
            or any(k in fg_title for k in ("powershell", "command prompt", "kairon", "visual studio", "antigravity"))
        )
        if not is_shell_or_ide:
            return True

        candidates = edit_ppt_hwnds or web_pres_hwnds
        if candidates:
            return _bring_window_to_front_nt(candidates[0])
    except Exception:
        pass
    return False


def _build_sendinput_kb_struct(vk_code: int, scan_code: int, flags: int):
    """Windows 64/32-bit SendInput API uyumlu INPUT ctypes yapisini olusturur."""
    import ctypes
    from ctypes import wintypes

    class _MOUSEINPUT(ctypes.Structure):
        _fields_ = [
            ("dx", wintypes.LONG),
            ("dy", wintypes.LONG),
            ("mouseData", wintypes.DWORD),
            ("dwFlags", wintypes.DWORD),
            ("time", wintypes.DWORD),
            ("dwExtraInfo", ctypes.c_size_t),
        ]

    class _KEYBDINPUT(ctypes.Structure):
        _fields_ = [
            ("wVk", wintypes.WORD),
            ("wScan", wintypes.WORD),
            ("dwFlags", wintypes.DWORD),
            ("time", wintypes.DWORD),
            ("dwExtraInfo", ctypes.c_size_t),
        ]

    class _HARDWAREINPUT(ctypes.Structure):
        _fields_ = [
            ("uMsg", wintypes.DWORD),
            ("wParamL", wintypes.WORD),
            ("wParamH", wintypes.WORD),
        ]

    class _INPUT_UNION(ctypes.Union):
        _fields_ = [
            ("mi", _MOUSEINPUT),
            ("ki", _KEYBDINPUT),
            ("hi", _HARDWAREINPUT),
        ]

    class _INPUT(ctypes.Structure):
        _fields_ = [
            ("type", wintypes.DWORD),
            ("u", _INPUT_UNION),
        ]

    inp = _INPUT()
    inp.type = 1  # INPUT_KEYBOARD
    inp.u.ki = _KEYBDINPUT(wVk=vk_code, wScan=scan_code, dwFlags=flags, time=0, dwExtraInfo=0)
    return _INPUT, inp


def _effective_slide_vk_nt(vk_code: int) -> int:
    """PowerPoint Duzenleme ve PDF goruntuleyicilerde Ok yerine PageDown/PageUp kullanir."""
    if vk_code not in (0x25, 0x27):
        return vk_code
    try:
        import win32gui

        fg = win32gui.GetForegroundWindow()
        cls = (win32gui.GetClassName(fg) or "") if fg else ""
        title = (win32gui.GetWindowText(fg) or "").lower() if fg else ""
        if cls == "PPTFrameClass" or any(k in title for k in (".pdf", "acrobat", "foxit", "sumatra")):
            return 0x22 if vk_code == 0x27 else 0x21  # VK_NEXT / VK_PRIOR
    except Exception:
        pass
    return vk_code


def _try_powerpoint_com_nt(vk_code: int) -> bool:
    """PowerPoint aciksa COM uzerinden slayt gosterisinde veya duzenleme gorunumunde direkt slayt degistirir."""
    if os.name != "nt" or vk_code not in (0x25, 0x27, 0x1B, 0x42):
        return False
    co_inited = False
    try:
        import pythoncom
        import win32com.client
        import win32gui

        pythoncom.CoInitialize()
        co_inited = True

        fg = win32gui.GetForegroundWindow()
        fg_cls = (win32gui.GetClassName(fg) or "") if fg else ""
        fg_title = (win32gui.GetWindowText(fg) or "").lower() if fg else ""
        is_ppt_fg = (fg_cls in ("screenClass", "PPTFrameClass")) or ("powerpoint" in fg_title)

        ppt = win32com.client.GetActiveObject("PowerPoint.Application")
        if ppt.SlideShowWindows.Count >= 1:
            view = ppt.SlideShowWindows(1).View
            if vk_code == 0x27:
                view.Next()
                return True
            if vk_code == 0x25:
                view.Previous()
                return True
            if vk_code == 0x1B:
                view.Exit()
                return True
            if vk_code == 0x42:
                view.State = 1 if view.State == 3 else 3  # ppSlideShowBlackScreen <-> Running
                return True
        if is_ppt_fg and ppt.Windows.Count >= 1 and vk_code in (0x25, 0x27):
            win = ppt.ActiveWindow
            cur_idx = int(win.View.Slide.SlideIndex)
            total = int(ppt.ActivePresentation.Slides.Count)
            if vk_code == 0x27 and cur_idx < total:
                win.View.GotoSlide(cur_idx + 1)
                return True
            if vk_code == 0x25 and cur_idx > 1:
                win.View.GotoSlide(cur_idx - 1)
                return True
    except Exception:
        pass
    finally:
        if co_inited:
            try:
                import pythoncom

                pythoncom.CoUninitialize()
            except Exception:
                pass
    return False


def _send_key_vk(vk_code: int) -> None:
    """PowerPoint COM + Windows SendInput (donanim scan-code ve KEYEVENTF_EXTENDEDKEY) + pynput."""
    if os.name == "nt":
        if _try_powerpoint_com_nt(vk_code):
            return
        try:
            import ctypes

            user32 = ctypes.windll.user32
            eff_vk = _effective_slide_vk_nt(vk_code)
            scan = user32.MapVirtualKeyW(eff_vk, 0) & 0xFF
            ext_flag = 0x0001 if eff_vk in (0x21, 0x22, 0x23, 0x24, 0x25, 0x26, 0x27, 0x28, 0x2D, 0x2E) else 0x0000

            _INPUT, down_inp = _build_sendinput_kb_struct(eff_vk, scan, ext_flag)
            _, up_inp = _build_sendinput_kb_struct(eff_vk, scan, ext_flag | 0x0002)

            if user32.SendInput(1, ctypes.byref(down_inp), ctypes.sizeof(_INPUT)) == 1:
                time.sleep(0.025)
                if user32.SendInput(1, ctypes.byref(up_inp), ctypes.sizeof(_INPUT)) == 1:
                    return

            user32.keybd_event(eff_vk, scan, ext_flag, 0)
            time.sleep(0.025)
            user32.keybd_event(eff_vk, scan, ext_flag | 0x0002, 0)
            return
        except Exception:
            pass
    from pynput.keyboard import Controller, Key
    kb = Controller()
    key_map = {
        0x27: Key.right,
        0x25: Key.left,
        0x22: Key.page_down,
        0x21: Key.page_up,
        0x1B: Key.esc,
        0x42: "b",
    }
    k = key_map.get(vk_code, Key.right)
    kb.press(k)
    time.sleep(0.025)
    kb.release(k)


def _lock_windows_screen() -> bool:
    """Windows oturum ekranini aninda kilitler."""
    if os.name != "nt":
        return False
    import ctypes
    return bool(ctypes.windll.user32.LockWorkStation())


def tool_presentation_control(action: str) -> Dict[str, Any]:
    """Sunum kontrolu (sonraki/onceki slayt, durdur, siyah ekran) ve PC ekran kilitleme."""
    act = (action or "").strip().lower()
    alias = {
        "next": "slide_next",
        "sonraki": "slide_next",
        "ileri": "slide_next",
        "slide_next": "slide_next",
        "prev": "slide_prev",
        "previous": "slide_prev",
        "onceki": "slide_prev",
        "geri": "slide_prev",
        "slide_prev": "slide_prev",
        "stop": "presentation_stop",
        "durdur": "presentation_stop",
        "pause": "presentation_stop",
        "presentation_stop": "presentation_stop",
        "black": "presentation_black",
        "siyah": "presentation_black",
        "karart": "presentation_black",
        "presentation_black": "presentation_black",
        "lock": "lock_screen",
        "kilitle": "lock_screen",
        "kilit": "lock_screen",
        "lock_screen": "lock_screen",
    }
    canonical = alias.get(act, act)
    try:
        if canonical == "slide_next":
            _focus_slideshow_window()
            _send_key_vk(0x27)  # VK_RIGHT
            return {"status": "ok", "action": canonical, "message": "Sonraki slayta gecildi (Right)."}
        elif canonical == "slide_prev":
            _focus_slideshow_window()
            _send_key_vk(0x25)  # VK_LEFT
            return {"status": "ok", "action": canonical, "message": "Onceki slayta donuldu (Left)."}
        elif canonical == "presentation_stop":
            _focus_slideshow_window()
            _send_key_vk(0x1B)  # VK_ESCAPE
            return {"status": "ok", "action": canonical, "message": "Sunum durduruldu (ESC)."}
        elif canonical == "presentation_black":
            _focus_slideshow_window()
            _send_key_vk(0x42)  # 'B' - Black screen pause
            return {"status": "ok", "action": canonical, "message": "Sunum siyah ekrana alindi (B)."}
        elif canonical == "lock_screen":
            ok = _lock_windows_screen()
            return {
                "status": "ok" if ok else "error",
                "action": canonical,
                "message": "PC ekrani kilitlendi." if ok else "Ekran kilitleme desteklenmiyor."
            }
        else:
            return {"status": "error", "message": f"Bilinmeyen sunum/gesture komutu: {action}"}
    except Exception as e:
        return {"status": "error", "message": f"Sunum komutu hatasi: {e}"}


def tool_open_app(app_name: str) -> Dict[str, Any]:
    """Sistem uygulamalarini acar."""
    a = (app_name or "").lower().strip()
    try:
        if any(x in a for x in ["not defter", "notepad"]):
            subprocess.Popen(["notepad.exe"])
            return {"status": "ok", "message": "Not Defteri baslatildi."}
        elif any(x in a for x in ["hesap", "calc"]):
            subprocess.Popen(["calc.exe"])
            return {"status": "ok", "message": "Hesap Makinesi baslatildi."}
        elif any(x in a for x in ["tarayici", "tarayıcı", "chrome", "google", "browser"]):
            webbrowser.open("https://google.com")
            return {"status": "ok", "message": "Web tarayicisi baslatildi."}
        elif any(x in a for x in ["explorer", "klasor", "dosya gezgini"]):
            subprocess.Popen(["explorer.exe", str(SAFE_ROOTS["desktop"])])
            return {"status": "ok", "message": "Dosya Gezgini masaustunde acildi."}
        else:
            return {"status": "error", "message": f"'{app_name}' uygulamasi icin guvenli baslatici bulunamadi."}
    except Exception as e:
        return {"status": "error", "message": f"Uygulama baslatilamadi: {e}"}


# ==========================================
# MASAUSTU SIMGE / KLASOR HIZALAMA ARACI (WIN32)
# ==========================================

_LVM_GETITEMCOUNT = 0x1004
_LVM_GETITEMPOSITION = 0x1010
_LVM_SETITEMPOSITION = 0x100F
_LVM_SETITEMPOSITION32 = 0x1031
_LVM_GETITEMSPACING = 0x1033
_LVM_SETEXTENDEDLISTVIEWSTYLE = 0x1036
_LVM_GETEXTENDEDLISTVIEWSTYLE = 0x1037
_LVM_GETITEMTEXTW = 0x1073
_LVS_AUTOARRANGE = 0x0100
_LVS_EX_SNAPTOGRID = 0x00080000
_WM_SETREDRAW = 0x000B
_GWL_STYLE = -16
_SPI_GETWORKAREA = 0x0030


def _desktop_item_categories() -> tuple[set, set]:
    """Kullanici Masaustu ve Ortak Masaustu altindaki klasor ve uygulama kisayollarini siniflandirir."""
    dirs = set()
    shortcuts = set()
    roots = [SAFE_ROOTS["desktop"]]
    pub = Path(os.environ.get("PUBLIC", r"C:\Users\Public")) / "Desktop"
    if pub.exists() and pub != SAFE_ROOTS["desktop"]:
        roots.append(pub)
    for root in roots:
        try:
            for item in root.iterdir():
                if item.is_dir():
                    dirs.add(item.name.casefold())
                elif item.is_file() and item.suffix.lower() in (".lnk", ".url", ".appref-ms", ".exe"):
                    shortcuts.add(item.stem.casefold())
                    shortcuts.add(item.name.casefold())
        except Exception:
            pass
    return dirs, shortcuts


def _desktop_folder_names() -> set:
    dirs, _ = _desktop_item_categories()
    return dirs


def _find_desktop_listview_hwnd() -> int:
    """Windows Masaustu ikonlarini yoneten SysListView32 pencere kolunu bulur."""
    if sys.platform != "win32":
        return 0
    user32 = ctypes.windll.user32
    progman = user32.FindWindowW("Progman", None)
    defview = user32.FindWindowExW(progman, 0, "SHELLDLL_DefView", None) if progman else 0
    if not defview:
        found: List[int] = []

        @ctypes.WINFUNCTYPE(ctypes.c_bool, ctypes.c_void_p, ctypes.c_void_p)
        def _enum_cb(hwnd, _lparam):
            dv = user32.FindWindowExW(hwnd, 0, "SHELLDLL_DefView", None)
            if dv:
                found.append(dv)
                return False
            return True

        user32.EnumWindows(_enum_cb, 0)
        defview = found[0] if found else 0
    if not defview:
        return 0
    return int(user32.FindWindowExW(defview, 0, "SysListView32", None) or 0)


def _read_desktop_state() -> Dict[str, Any]:
    """Masaustu SysListView32 ikon konumlarini, isimlerini, izgarasini ve calisma alanini okur."""
    if sys.platform != "win32":
        return {"status": "error", "message": "Masaustu simge hizalama sadece Windows uzerinde desteklenir."}

    import ctypes.wintypes as wt

    user32 = ctypes.windll.user32
    kernel32 = ctypes.windll.kernel32
    lv = _find_desktop_listview_hwnd()
    if not lv:
        return {"status": "error", "message": "Windows Masaustu simge listesi (SysListView32) bulunamadi."}

    visible = bool(user32.IsWindowVisible(lv))
    if not visible:
        return {
            "status": "error",
            "message": "Masaustu simgeleri Windows'ta gizli gorunuyor. Sag tik -> Gorunum -> Masaustu ogelerini goster acik olmali.",
        }

    get_style = user32.GetWindowLongPtrW if hasattr(user32, "GetWindowLongPtrW") else user32.GetWindowLongW
    style = int(get_style(lv, _GWL_STYLE))
    exstyle = int(user32.SendMessageW(lv, _LVM_GETEXTENDEDLISTVIEWSTYLE, 0, 0))
    autoarrange = bool(style & _LVS_AUTOARRANGE)
    snapgrid = bool(exstyle & _LVS_EX_SNAPTOGRID)

    spacing = int(user32.SendMessageW(lv, _LVM_GETITEMSPACING, 0, 0))
    cell_w = max(48, spacing & 0xFFFF)
    cell_h = max(48, (spacing >> 16) & 0xFFFF)

    wa = wt.RECT()
    user32.SystemParametersInfoW(_SPI_GETWORKAREA, 0, ctypes.byref(wa), 0)
    scale = 1.0
    try:
        if hasattr(user32, "GetDpiForWindow") and hasattr(user32, "GetDpiForSystem"):
            dpi_win = int(user32.GetDpiForWindow(lv) or 0)
            dpi_sys = int(user32.GetDpiForSystem() or 0)
            if dpi_win > 0 and dpi_sys > 0 and dpi_win != dpi_sys:
                scale = float(dpi_win) / float(dpi_sys)
    except Exception:
        scale = 1.0
    workarea = (
        int(round(wa.left * scale)),
        int(round(wa.top * scale)),
        int(round(wa.right * scale)),
        int(round(wa.bottom * scale)),
    )

    count = int(user32.SendMessageW(lv, _LVM_GETITEMCOUNT, 0, 0))
    if count <= 0:
        return {
            "status": "ok",
            "hwnd": lv,
            "autoarrange": autoarrange,
            "snapgrid": snapgrid,
            "cell_w": cell_w,
            "cell_h": cell_h,
            "workarea": workarea,
            "items": [],
        }

    pid = wt.DWORD()
    user32.GetWindowThreadProcessId(lv, ctypes.byref(pid))
    # PROCESS_VM_OPERATION | PROCESS_VM_READ | PROCESS_VM_WRITE
    hproc = kernel32.OpenProcess(0x0008 | 0x0010 | 0x0020, False, pid.value)
    if not hproc:
        return {"status": "error", "message": "Explorer islemine bellek erisimi acilamadi."}

    kernel32.VirtualAllocEx.restype = ctypes.c_void_p
    kernel32.VirtualAllocEx.argtypes = [wt.HANDLE, ctypes.c_void_p, ctypes.c_size_t, wt.DWORD, wt.DWORD]
    kernel32.VirtualFreeEx.argtypes = [wt.HANDLE, ctypes.c_void_p, ctypes.c_size_t, wt.DWORD]
    kernel32.WriteProcessMemory.argtypes = [wt.HANDLE, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_size_t, ctypes.POINTER(ctypes.c_size_t)]
    kernel32.ReadProcessMemory.argtypes = [wt.HANDLE, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_size_t, ctypes.POINTER(ctypes.c_size_t)]

    class LVITEMW(ctypes.Structure):
        _fields_ = [
            ("mask", wt.UINT), ("iItem", ctypes.c_int), ("iSubItem", ctypes.c_int),
            ("state", wt.UINT), ("stateMask", wt.UINT),
            ("pszText", ctypes.c_void_p), ("cchTextMax", ctypes.c_int),
            ("iImage", ctypes.c_int), ("lParam", ctypes.c_void_p),
            ("iIndent", ctypes.c_int), ("iGroupId", ctypes.c_int), ("cColumns", wt.UINT),
            ("puColumns", ctypes.c_void_p), ("piColFmt", ctypes.c_void_p), ("iGroup", ctypes.c_int),
        ]

    folder_names, shortcut_names = _desktop_item_categories()
    items: List[Dict[str, Any]] = []
    rem = kernel32.VirtualAllocEx(hproc, None, 4096, 0x3000, 0x04)
    if not rem:
        kernel32.CloseHandle(hproc)
        return {"status": "error", "message": "Explorer bellek tahsisi basarisiz oldu."}

    try:
        pt_addr = rem
        lv_addr = rem + 64
        txt_addr = rem + 256
        buf = (ctypes.c_wchar * 260)()
        pt = wt.POINT()
        for i in range(count):
            user32.SendMessageW(lv, _LVM_GETITEMPOSITION, i, pt_addr)
            kernel32.ReadProcessMemory(hproc, pt_addr, ctypes.byref(pt), ctypes.sizeof(pt), None)
            lvi = LVITEMW(mask=0x0001, iItem=i, iSubItem=0, pszText=txt_addr, cchTextMax=260)
            kernel32.WriteProcessMemory(hproc, lv_addr, ctypes.byref(lvi), ctypes.sizeof(lvi), None)
            user32.SendMessageW(lv, _LVM_GETITEMTEXTW, i, lv_addr)
            kernel32.ReadProcessMemory(hproc, txt_addr, buf, ctypes.sizeof(buf), None)
            name = buf.value
            nl = name.casefold()
            items.append({
                "index": i,
                "name": name,
                "x": int(pt.x),
                "y": int(pt.y),
                "is_folder": nl in folder_names,
                "is_shortcut": nl in shortcut_names,
            })
    finally:
        kernel32.VirtualFreeEx(hproc, rem, 0, 0x8000)
        kernel32.CloseHandle(hproc)

    return {
        "status": "ok",
        "hwnd": lv,
        "autoarrange": autoarrange,
        "snapgrid": snapgrid,
        "cell_w": cell_w,
        "cell_h": cell_h,
        "workarea": workarea,
        "items": items,
    }


def _apply_desktop_icon_moves(hwnd: int, moves: List[Dict[str, Any]]) -> int:
    """Hesaplanan yeni (x, y) koordinatlarini Windows Masaustu SysListView32 uzerine uygular."""
    if sys.platform != "win32" or not hwnd or not moves:
        return 0
    import ctypes.wintypes as wt

    user32 = ctypes.windll.user32
    kernel32 = ctypes.windll.kernel32
    pid = wt.DWORD()
    user32.GetWindowThreadProcessId(hwnd, ctypes.byref(pid))
    hproc = kernel32.OpenProcess(0x0008 | 0x0010 | 0x0020, False, pid.value)
    if not hproc:
        return 0

    kernel32.VirtualAllocEx.restype = ctypes.c_void_p
    kernel32.VirtualAllocEx.argtypes = [wt.HANDLE, ctypes.c_void_p, ctypes.c_size_t, wt.DWORD, wt.DWORD]
    kernel32.VirtualFreeEx.argtypes = [wt.HANDLE, ctypes.c_void_p, ctypes.c_size_t, wt.DWORD]
    kernel32.WriteProcessMemory.argtypes = [wt.HANDLE, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_size_t, ctypes.POINTER(ctypes.c_size_t)]

    rem = kernel32.VirtualAllocEx(hproc, None, 256, 0x3000, 0x04)
    if not rem:
        kernel32.CloseHandle(hproc)
        return 0

    applied = 0
    exstyle = int(user32.SendMessageW(hwnd, _LVM_GETEXTENDEDLISTVIEWSTYLE, 0, 0))
    had_snap = bool(exstyle & _LVS_EX_SNAPTOGRID)
    try:
        # Toplu tasima sirasinda dolu hucrelere carpip rastgele sicramayi onlemek icin SNAPTOGRID gecici durdurulur
        user32.SendMessageW(hwnd, _WM_SETREDRAW, 0, 0)
        if had_snap:
            user32.SendMessageW(hwnd, _LVM_SETEXTENDEDLISTVIEWSTYLE, _LVS_EX_SNAPTOGRID, 0)
        for mv in moves:
            pt = wt.POINT(int(mv["to_x"]), int(mv["to_y"]))
            kernel32.WriteProcessMemory(hproc, rem, ctypes.byref(pt), ctypes.sizeof(pt), None)
            ok = user32.SendMessageW(hwnd, _LVM_SETITEMPOSITION32, int(mv["index"]), rem)
            if not ok:
                lparam = ((int(mv["to_y"]) & 0xFFFF) << 16) | (int(mv["to_x"]) & 0xFFFF)
                ok = user32.SendMessageW(hwnd, _LVM_SETITEMPOSITION, int(mv["index"]), lparam)
            if ok:
                applied += 1
        if had_snap:
            user32.SendMessageW(hwnd, _LVM_SETEXTENDEDLISTVIEWSTYLE, _LVS_EX_SNAPTOGRID, _LVS_EX_SNAPTOGRID)
        user32.SendMessageW(hwnd, _WM_SETREDRAW, 1, 0)
        user32.InvalidateRect(hwnd, None, True)
        user32.UpdateWindow(hwnd)
    finally:
        if had_snap:
            user32.SendMessageW(hwnd, _LVM_SETEXTENDEDLISTVIEWSTYLE, _LVS_EX_SNAPTOGRID, _LVS_EX_SNAPTOGRID)
        user32.SendMessageW(hwnd, _WM_SETREDRAW, 1, 0)
        kernel32.VirtualFreeEx(hproc, rem, 0, 0x8000)
        kernel32.CloseHandle(hproc)
    return applied


def _infer_grid_origin(items: List[Dict[str, Any]], workarea: tuple, cell_w: int, cell_h: int) -> tuple:
    """Mevcut simgelerin moduler kalintisindan masaustu izgara baslangic ofsetini (origin_x, origin_y) bulur."""
    wa_l, wa_t, _, _ = workarea
    if not items:
        return (14, 2)
    rx_counts: Dict[int, int] = {}
    ry_counts: Dict[int, int] = {}
    for it in items:
        rx = (int(it["x"]) - wa_l) % cell_w
        ry = (int(it["y"]) - wa_t) % cell_h
        rx_counts[rx] = rx_counts.get(rx, 0) + 1
        ry_counts[ry] = ry_counts.get(ry, 0) + 1
    ox = max(rx_counts.items(), key=lambda kv: kv[1])[0]
    oy = max(ry_counts.items(), key=lambda kv: kv[1])[0]
    return (ox, oy)


def _matches_icon_target(it: Dict[str, Any], target_norm: str) -> bool:
    if target_norm == "folders":
        return bool(it.get("is_folder"))
    if target_norm in ("shortcuts", "apps", "kisayollar"):
        return bool(it.get("is_shortcut"))
    if target_norm in ("folders_and_files", "non_shortcuts"):
        return not bool(it.get("is_shortcut"))
    if target_norm == "files":
        return not bool(it.get("is_folder")) and not bool(it.get("is_shortcut"))
    return True


def _pack_slots_for_group(
    selected: List[Dict[str, Any]],
    occupied: set,
    max_cols: int,
    max_rows: int,
    layout_norm: str,
    pos_norm: str,
) -> List[tuple]:
    """Secili simge grubunu belirtilen yon ve kenara (sol/sag/orta) carpisma olmadan yerlestirir."""
    center_col = (max_cols - 1) / 2.0
    if pos_norm in ("top_center", "top_left", "left", "top_right", "right"):
        pref_row = 0
    elif pos_norm in ("bottom_center", "bottom_left", "bottom_right"):
        pref_row = max_rows - 1
    else:
        pref_row = max_rows // 2

    is_left_anchor = pos_norm in ("left", "top_left", "bottom_left")
    is_right_anchor = pos_norm in ("right", "top_right", "bottom_right")

    def _row_priority() -> List[int]:
        if pos_norm in ("bottom_left", "bottom_right", "bottom_center"):
            return list(range(max_rows - 1, -1, -1))
        if is_left_anchor or is_right_anchor or pos_norm == "top_center":
            return list(range(max_rows))
        return sorted(range(max_rows), key=lambda r: (abs(r - pref_row), r))

    def _col_priority() -> List[int]:
        if is_right_anchor:
            return list(range(max_cols - 1, -1, -1))
        if is_left_anchor:
            return list(range(max_cols))
        pref_col = int(round(center_col))
        return sorted(range(max_cols), key=lambda c: (abs(c - pref_col), c))

    def _find_contiguous_span(row: int, length: int) -> Optional[List[tuple]]:
        best_span = None
        best_dist = 1e9
        target_mid = 0.0 if is_left_anchor else ((max_cols - 1) if is_right_anchor else center_col)
        for c0 in range(0, max_cols - length + 1):
            if all((c, row) not in occupied for c in range(c0, c0 + length)):
                mid = c0 + (length - 1) / 2.0
                d = abs(mid - target_mid)
                if d < best_dist:
                    best_dist = d
                    best_span = [(c, row) for c in range(c0, c0 + length)]
        return best_span

    slots: List[tuple] = []
    n_items = len(selected)
    if n_items == 0:
        return slots

    if layout_norm == "vertical":
        cols = _col_priority()
        rows = list(range(max_rows - 1, -1, -1)) if pos_norm in ("bottom_left", "bottom_right") else list(range(max_rows))
        for col in cols:
            for row in rows:
                if (col, row) not in occupied:
                    slots.append((col, row))
                    occupied.add((col, row))
                    if len(slots) == n_items:
                        return slots
    else:
        for row in _row_priority():
            if n_items <= max_cols:
                span = _find_contiguous_span(row, n_items)
                if span and len(span) == n_items:
                    for cell in span:
                        occupied.add(cell)
                    return span
        # Sigmiyorsa satirlara tercih edilen taraftan baslayarak diz
        rem = n_items
        for row in _row_priority():
            if rem <= 0:
                break
            free_cols = [c for c in range(max_cols) if (c, row) not in occupied]
            if is_left_anchor:
                free_cols.sort()
            elif is_right_anchor:
                free_cols.sort(reverse=True)
            else:
                free_cols.sort(key=lambda c: (abs(c - center_col), c))
            take = sorted(free_cols[:rem])
            for c in take:
                slots.append((c, row))
                occupied.add((c, row))
            rem -= len(take)

    if len(slots) < n_items:
        for row in _row_priority():
            for col in _col_priority():
                if (col, row) not in occupied:
                    slots.append((col, row))
                    occupied.add((col, row))
                    if len(slots) == n_items:
                        return slots
    return slots


def plan_desktop_icon_layout(
    items: List[Dict[str, Any]],
    workarea: tuple,
    cell_w: int,
    cell_h: int,
    target: str = "folders",
    region: str = "center",
    layout: str = "horizontal",
    position: str = "center",
    names: Optional[List[str]] = None,
    sort_by: str = "visual",
    left_target: str = "",
    right_target: str = "",
) -> Dict[str, Any]:
    """Secilen masaustu simgelerini carpisma olmadan yan yana / alt alta / ortada veya sag-sol bolunmus hizalar."""
    if not items:
        return {"status": "error", "message": "Masaustunde hizalanacak simge bulunamadi.", "moves": []}

    wa_l, wa_t, wa_r, wa_b = workarea
    wa_w = max(cell_w, wa_r - wa_l)
    wa_h = max(cell_h, wa_b - wa_t)
    ox, oy = _infer_grid_origin(items, workarea, cell_w, cell_h)

    max_cols = max(1, (wa_w - ox) // cell_w)
    max_rows = max(1, (wa_h - oy) // cell_h)
    s_norm = (sort_by or "visual").lower().strip()
    l_norm = (layout or "horizontal").lower().strip()

    def _sort_group(grp: List[Dict[str, Any]], group_layout: str) -> None:
        if s_norm in ("alpha", "name", "alfabetik", "isim"):
            grp.sort(key=lambda it: (_fold_tr(it["name"]), it["name"].casefold()))
        elif group_layout == "vertical":
            grp.sort(key=lambda it: (it["y"], it["x"], it["name"].casefold()))
        else:
            grp.sort(key=lambda it: (it["x"], it["y"], it["name"].casefold()))

    # Ikili bolunmus yerlesim: sol tarafa klasor/dosya, sag tarafa kisayollar vb.
    lt_norm = (left_target or "").lower().strip()
    rt_norm = (right_target or "").lower().strip()
    if lt_norm or rt_norm:
        left_items: List[Dict[str, Any]] = [it for it in items if lt_norm and _matches_icon_target(it, lt_norm)]
        left_idx = {it["index"] for it in left_items}
        right_items: List[Dict[str, Any]] = [
            it for it in items if rt_norm and it["index"] not in left_idx and _matches_icon_target(it, rt_norm)
        ]
        right_idx = {it["index"] for it in right_items}
        moved_idx = left_idx | right_idx
        if not moved_idx:
            return {"status": "error", "message": "Sag veya sol tarafa yerlestirilecek uygun masaustu simgesi bulunamadi.", "moves": []}

        _sort_group(left_items, "vertical")
        _sort_group(right_items, "vertical")
        occupied = set()
        for it in items:
            if it["index"] in moved_idx:
                continue
            col = max(0, min(max_cols - 1, round((it["x"] - wa_l - ox) / cell_w)))
            row = max(0, min(max_rows - 1, round((it["y"] - wa_t - oy) / cell_h)))
            occupied.add((col, row))

        left_slots = _pack_slots_for_group(left_items, occupied, max_cols, max_rows, "vertical", "top_left")
        right_slots = _pack_slots_for_group(right_items, occupied, max_cols, max_rows, "vertical", "top_right")

        moves = []
        for it, (col, row) in list(zip(left_items, left_slots)) + list(zip(right_items, right_slots)):
            moves.append({
                "index": it["index"],
                "name": it["name"],
                "from_x": int(it["x"]),
                "from_y": int(it["y"]),
                "to_x": int(wa_l + ox + col * cell_w),
                "to_y": int(wa_t + oy + row * cell_h),
            })
        return {
            "status": "ok",
            "origin": (ox, oy),
            "cell": (cell_w, cell_h),
            "selected_count": len(moves),
            "moves": moves,
        }

    t_norm = (target or "folders").lower().strip()
    r_norm = (region or "center").lower().strip()
    p_norm = (position or "center").lower().strip()
    name_filters = [n.strip().casefold() for n in (names or []) if n and n.strip()]

    def _in_region(it: Dict[str, Any], band: str, center_lo: float = 0.33, center_hi: float = 0.72) -> bool:
        cx_norm = (float(it["x"]) + cell_w * 0.5 - wa_l) / float(wa_w)
        cy_norm = (float(it["y"]) + cell_h * 0.5 - wa_t) / float(wa_h)
        if band == "center":
            return center_lo <= cx_norm <= center_hi
        if band == "left":
            return cx_norm < 0.34
        if band == "right":
            return cx_norm > 0.66
        if band == "top":
            return cy_norm < 0.45
        if band == "bottom":
            return cy_norm > 0.55
        return True

    typed = [it for it in items if _matches_icon_target(it, t_norm)]
    if name_filters:
        selected = [
            it for it in typed
            if any(nf == it["name"].casefold() or nf in it["name"].casefold() for nf in name_filters)
        ]
    elif r_norm == "center":
        selected = [it for it in typed if _in_region(it, "center", 0.33, 0.72)]
        if not selected:
            selected = [it for it in typed if _in_region(it, "center", 0.25, 0.75)]
    elif r_norm != "all":
        selected = [it for it in typed if _in_region(it, r_norm)]
    else:
        selected = list(typed)

    if not selected:
        return {
            "status": "error",
            "message": f"Masaustunde '{region}' bolgesinde kriterlere uygun oge bulunamadi.",
            "moves": [],
        }

    _sort_group(selected, l_norm)

    selected_indices = {it["index"] for it in selected}
    occupied = set()
    for it in items:
        if it["index"] in selected_indices:
            continue
        col = max(0, min(max_cols - 1, round((it["x"] - wa_l - ox) / cell_w)))
        row = max(0, min(max_rows - 1, round((it["y"] - wa_t - oy) / cell_h)))
        occupied.add((col, row))

    slots = _pack_slots_for_group(selected, occupied, max_cols, max_rows, l_norm, p_norm)

    moves = []
    for it, (col, row) in zip(selected, slots):
        new_x = int(wa_l + ox + col * cell_w)
        new_y = int(wa_t + oy + row * cell_h)
        moves.append({
            "index": it["index"],
            "name": it["name"],
            "from_x": int(it["x"]),
            "from_y": int(it["y"]),
            "to_x": new_x,
            "to_y": new_y,
        })

    return {
        "status": "ok",
        "origin": (ox, oy),
        "cell": (cell_w, cell_h),
        "selected_count": len(moves),
        "moves": moves,
    }


def tool_arrange_desktop_icons(
    target: str = "folders",
    region: str = "center",
    layout: str = "horizontal",
    position: str = "center",
    names: Optional[List[str]] = None,
    sort_by: str = "visual",
    left_target: str = "",
    right_target: str = "",
) -> Dict[str, Any]:
    """Windows Masaustundeki klasor, dosya veya uygulama kisayollarini carpisma olmadan duzenli hizalar."""
    state = _read_desktop_state()
    if state.get("status") != "ok":
        return state

    if state.get("autoarrange"):
        return {
            "status": "error",
            "message": (
                "Windows Masaustunde 'Simgeleri otomatik duzenle' secenegi acik oldugu icin simgeler "
                "manuel konuma tasinamadi. Masaustunde sag tik -> Gorunum -> Simgeleri otomatik duzenle tikini kaldirin."
            ),
        }

    plan = plan_desktop_icon_layout(
        items=state["items"],
        workarea=state["workarea"],
        cell_w=state["cell_w"],
        cell_h=state["cell_h"],
        target=target,
        region=region,
        layout=layout,
        position=position,
        names=names,
        sort_by=sort_by,
        left_target=left_target,
        right_target=right_target,
    )
    if plan.get("status") != "ok":
        return plan

    moves = plan["moves"]
    applied = _apply_desktop_icon_moves(state["hwnd"], moves)
    moved_names = [m["name"] for m in moves]
    if applied <= 0:
        return {"status": "error", "message": "Masaustu simge konumlari Windows Explorer tarafindan guncellenemedi."}

    preview = ", ".join(moved_names[:6])
    if len(moved_names) > 6:
        preview += f" ve {len(moved_names) - 6} oge daha"
    if left_target or right_target:
        duzen_adi = "sag-sol bolunmus duzende"
    else:
        duzen_adi = "alt alta" if (layout or "").lower() == "vertical" else "yan yana"
    return {
        "status": "ok",
        "moved_count": applied,
        "moved_items": moved_names,
        "message": f"Masaustundeki {applied} oge ({preview}) basariyla {duzen_adi} hizalandi.",
    }


# ==========================================
# GROQ TOOL CALLING SEMALARI (JSON Schemas)
# ==========================================

AGENT_TOOLS = [
    {
        "type": "function",
        "function": {
            "name": "search_files",
            "description": "Masaustu, Belgeler, Indirilenler veya tum sabit suruculerde (C:, D:, E: dahil) dosya/belge adina gore hizli arama yapar. Dosya arama isteklerinde list_files yerine MUTLAKA bunu kullan.",
            "parameters": {
                "type": "object",
                "properties": {
                    "query": {
                        "type": "string",
                        "description": "Aranacak dosya veya belge adi anahtar kelimeleri (orn: 'staj defteri')"
                    },
                    "scope": {
                        "type": "string",
                        "description": "Arama kapsami: 'all_drives' (masaustu + tum suruculer), 'user' (kullanici klasorleri), 'desktop', 'documents', 'downloads'"
                    },
                    "extension": {
                        "type": "string",
                        "description": "Uzanti filtresi (orn: .pdf, .docx veya hepsi icin *)"
                    }
                },
                "required": ["query"]
            }
        }
    },
    {
        "type": "function",
        "function": {
            "name": "list_files",
            "description": "Masaustu, Indirilenler veya Belgeler klasorundeki dosyalari listeler, sayar veya filtreler (orn: kac tane pdf dosyasi var).",
            "parameters": {
                "type": "object",
                "properties": {
                    "folder": {
                        "type": "string",
                        "description": "Taranacak klasor konumu: 'downloads' (indirilenler), 'desktop' (masaüstü) veya 'documents' (belgeler)"
                    },
                    "extension": {
                        "type": "string",
                        "description": "Dosya uzantisi filtresi (orn: .pdf, .txt, .docx veya hepsi icin *)"
                    }
                },
                "required": ["folder"]
            }
        }
    },
    {
        "type": "function",
        "function": {
            "name": "create_file",
            "description": "Masaustunde veya izinli klasorde yeni bir metin/kod dosyasi olusturur ve icine icerik yazar.",
            "parameters": {
                "type": "object",
                "properties": {
                    "filename": {
                        "type": "string",
                        "description": "Olusturulacak dosya adi (orn: Kairon-text.txt, notlar.txt)"
                    },
                    "content": {
                        "type": "string",
                        "description": "Dosyanin icine yazilacak metin veya icerik"
                    },
                    "folder": {
                        "type": "string",
                        "description": "Hedef klasor (varsayilan: desktop, downloads, documents)"
                    }
                },
                "required": ["filename"]
            }
        }
    },
    {
        "type": "function",
        "function": {
            "name": "create_or_edit_word",
            "description": "Microsoft Word (.docx) belgesi olusturur veya mevcut Word belgesine icerik/baslik ekler.",
            "parameters": {
                "type": "object",
                "properties": {
                    "filename": {
                        "type": "string",
                        "description": "Word dosya adi (orn: Rapor.docx)"
                    },
                    "title": {
                        "type": "string",
                        "description": "Belge basligi"
                    },
                    "content": {
                        "type": "string",
                        "description": "Belge icerik paragraflari veya maddeleri"
                    },
                    "folder": {
                        "type": "string",
                        "description": "Hedef klasor (desktop, downloads, documents)"
                    }
                },
                "required": ["filename"]
            }
        }
    },
    {
        "type": "function",
        "function": {
            "name": "convert_document",
            "description": "PDF, Word ve Metin belgeleri arasinda donusum yapar (orn: PDF'i Word'e veya Metne cevirir, Metni Word yapar).",
            "parameters": {
                "type": "object",
                "properties": {
                    "filename": {
                        "type": "string",
                        "description": "Donusturulecek kaynak dosya adi (orn: tez.pdf)"
                    },
                    "target_format": {
                        "type": "string",
                        "description": "Hedef format ('docx', 'txt')"
                    },
                    "folder": {
                        "type": "string",
                        "description": "Dosyanin bulundugu klasor"
                    }
                },
                "required": ["filename", "target_format"]
            }
        }
    },
    {
        "type": "function",
        "function": {
            "name": "capture_screen",
            "description": "Bilgisayar ekraninin anlik ekran goruntusunu alir ve kaydeder. Kullanici ekran goruntusu / resim istediyse ardindan mutlaka send_telegram ile gonder.",
            "parameters": {
                "type": "object",
                "properties": {
                    "save_filename": {
                        "type": "string",
                        "description": "Kaydedilecek resim adi (varsayilan: Ekran_Goruntusu.png)"
                    },
                    "folder": {
                        "type": "string",
                        "description": "Kayit klasoru (desktop, downloads, documents)"
                    }
                }
            }
        }
    },
    {
        "type": "function",
        "function": {
            "name": "analyze_screen",
            "description": "Ekrani yakalayip OCR ile metinleri okur ve acik uygulamalari analiz eder. Kullanici yalnizca ekrandaki seyleri ozetlemeni istediginde send_telegram=false birak (metin ozeti mobile gider); sadece goruntu/resim istendiyse send_telegram=true yap.",
            "parameters": {
                "type": "object",
                "properties": {
                    "custom_question": {
                        "type": "string",
                        "description": "Kullanicinin analiz istegi (orn: 'Ekrandaki seyleri ozetle', 'IDE'deki derleme bitti mi?')"
                    },
                    "send_telegram": {
                        "type": "boolean",
                        "description": "Kullanici ekran goruntusu/resim/telegram istediyse true, sadece metin ozeti istediyse false"
                    }
                }
            }
        }
    },
    {
        "type": "function",
        "function": {
            "name": "send_telegram",
            "description": "Kullaniciya Telegram uzerinden anlik bildirim, dosya (PDF, Word, TXT vb.) veya fotograf gonderir.",
            "parameters": {
                "type": "object",
                "properties": {
                    "message": {
                        "type": "string",
                        "description": "Gonderilecek mesaj metni veya dosya aciklamasi (caption)"
                    },
                    "file_path": {
                        "type": "string",
                        "description": "Telegram ile kullaniciya gonderilecek dosyanin tam yolu veya adi (orn: rapor.pdf, tez.docx, ekran.png)"
                    }
                },
                "required": ["message"]
            }
        }
    },
    {
        "type": "function",
        "function": {
            "name": "create_folder",
            "description": "Masaustunde veya izinli klasorde yeni bir dizin/klasor olusturur.",
            "parameters": {
                "type": "object",
                "properties": {
                    "folder_name": {
                        "type": "string",
                        "description": "Olusturulacak klasorun adi (orn: Kairon-Projeleri, Belgelerim)"
                    },
                    "parent_folder": {
                        "type": "string",
                        "description": "Ust klasor (varsayilan: desktop)"
                    }
                },
                "required": ["folder_name"]
            }
        }
    },
    {
        "type": "function",
        "function": {
            "name": "delete_file",
            "description": "Masaustu veya klasorden belirtilen dosyayi guvenli sekilde siler.",
            "parameters": {
                "type": "object",
                "properties": {
                    "filename": {
                        "type": "string",
                        "description": "Silinecek dosya adi (orn: 1.pdf, gecici.txt)"
                    },
                    "folder": {
                        "type": "string",
                        "description": "Dosyanin bulundugu klasor (varsayilan: desktop)"
                    }
                },
                "required": ["filename"]
            }
        }
    },
    {
        "type": "function",
        "function": {
            "name": "read_file",
            "description": "Belirtilen metin (.txt, .md, .py), Word (.docx) veya PDF belgesinin icerigini okur.",
            "parameters": {
                "type": "object",
                "properties": {
                    "filename": {
                        "type": "string",
                        "description": "Okunacak dosya adi (orn: rapor.pdf, not.txt, tez.docx)"
                    },
                    "folder": {
                        "type": "string",
                        "description": "Klasor (varsayilan: desktop)"
                    }
                },
                "required": ["filename"]
            }
        }
    },
    {
        "type": "function",
        "function": {
            "name": "organize_files",
            "description": "Masaustundeki dosyalari kategorilerine (PDF, Gorseller vb.) ayirir ya da belirli turdeki dosyalari bir klasore tasir.",
            "parameters": {
                "type": "object",
                "properties": {
                    "pattern": {
                        "type": "string",
                        "description": "Tasinacak dosya turu (orn: 'pdf' ya da tum masaustunu toplamak icin 'all')"
                    },
                    "target_folder": {
                        "type": "string",
                        "description": "Hedef klasor adi (varsayilan: PDF_Belgeleri)"
                    },
                    "folder": {
                        "type": "string",
                        "description": "Klasor konumu"
                    }
                }
            }
        }
    },
    {
        "type": "function",
        "function": {
            "name": "open_application",
            "description": "Not Defteri, Hesap Makinesi, Tarayici gibi sistem uygulamalarini acar.",
            "parameters": {
                "type": "object",
                "properties": {
                    "app_name": {
                        "type": "string",
                        "description": "Uygulama adi (notepad, calc, browser, explorer)"
                    }
                },
                "required": ["app_name"]
            }
        }
    },
    {
        "type": "function",
        "function": {
            "name": "presentation_control",
            "description": "PowerPoint veya acik sunumda sonraki/onceki slayta gecer, sunumu durdurur, siyah ekrana alir ya da PC ekranini kilitler.",
            "parameters": {
                "type": "object",
                "properties": {
                    "action": {
                        "type": "string",
                        "description": "Eylem: 'slide_next', 'slide_prev', 'presentation_stop', 'presentation_black', 'lock_screen'"
                    }
                },
                "required": ["action"]
            }
        }
    },
    {
        "type": "function",
        "function": {
            "name": "arrange_desktop_icons",
            "description": "Windows masaustundeki klasorleri, uygulama kisayollarini veya dosyalari carpisma olmadan duzenli hizalar. Sag ve sol tarafa ayri tur gruplari yerlestirmek icin left_target ve right_target kullan.",
            "parameters": {
                "type": "object",
                "properties": {
                    "target": {
                        "type": "string",
                        "description": "Hizalama turu: 'folders' (klasorler), 'shortcuts' (uygulama kisayollari), 'files' (belgeler), 'folders_and_files' (kisayol haric klasor ve dosyalar), 'all' (tumu)"
                    },
                    "region": {
                        "type": "string",
                        "description": "Secim bolgesi: 'center' (ortada duranlar), 'all' (tumu), 'left', 'right', 'top', 'bottom'"
                    },
                    "layout": {
                        "type": "string",
                        "description": "Hizalama yonu: 'horizontal' (yan yana) veya 'vertical' (alt alta/sutun)"
                    },
                    "position": {
                        "type": "string",
                        "description": "Hedef yerlesim: 'center', 'left', 'top_left', 'bottom_left', 'right', 'top_right', 'bottom_right', 'top_center', 'bottom_center'"
                    },
                    "sort_by": {
                        "type": "string",
                        "description": "Siralama: 'visual' (mevcut sira) veya 'alpha' (alfabetik A-Z)"
                    },
                    "left_target": {
                        "type": "string",
                        "description": "Ikili duzende SOL tarafa yerlestirilecek tur (orn: 'folders_and_files' veya 'folders')"
                    },
                    "right_target": {
                        "type": "string",
                        "description": "Ikili duzende SAG tarafa yerlestirilecek tur (orn: 'shortcuts')"
                    },
                    "names": {
                        "type": "array",
                        "items": {"type": "string"},
                        "description": "Belirli klasor veya simge isimleri varsa listesi (istege bagli)"
                    }
                },
                "required": ["target", "layout"]
            }
        }
    }
]


async def dispatch_tool(name: str, arguments: Dict[str, Any], config: Any = None) -> Dict[str, Any]:
    """Gelen fonksiyon cagrisini ilgili araca yonlendirir ve asenkron olarak calistirir."""
    tg_token = getattr(config.telegram, "bot_token", "") if config and hasattr(config, "telegram") else ""
    tg_chat = getattr(config.telegram, "chat_id", "") if config and hasattr(config, "telegram") else ""
    tg_proxy = getattr(config.telegram, "proxy", "") if config and hasattr(config, "telegram") else ""

    if name == "search_files":
        return tool_search_files(
            query=arguments.get("query", ""),
            scope=arguments.get("scope", "all_drives"),
            extension=arguments.get("extension", "*"),
        )
    elif name == "list_files":
        return tool_list_files(
            folder=arguments.get("folder", "desktop"),
            extension=arguments.get("extension", "*")
        )
    elif name == "create_file":
        return tool_create_file(
            filename=arguments.get("filename", ""),
            content=arguments.get("content", ""),
            folder=arguments.get("folder", "desktop")
        )
    elif name == "create_or_edit_word":
        return tool_create_or_edit_word(
            filename=arguments.get("filename", ""),
            title=arguments.get("title", ""),
            content=arguments.get("content", ""),
            folder=arguments.get("folder", "desktop")
        )
    elif name == "convert_document":
        return tool_convert_document(
            filename=arguments.get("filename", ""),
            target_format=arguments.get("target_format", "docx"),
            folder=arguments.get("folder", "desktop")
        )
    elif name == "capture_screen":
        return tool_capture_screen(
            save_filename=arguments.get("save_filename", "Ekran_Goruntusu.png"),
            folder=arguments.get("folder", "desktop")
        )
    elif name == "analyze_screen":
        return await tool_analyze_screen(
            custom_question=arguments.get("custom_question", ""),
            send_telegram=bool(arguments.get("send_telegram", False)),
            bot_token=tg_token,
            chat_id=tg_chat,
            proxy=tg_proxy
        )
    elif name == "send_telegram":
        return await tool_send_telegram(
            message=arguments.get("message", ""),
            file_path=arguments.get("file_path") or arguments.get("photo_path") or arguments.get("document_path"),
            photo_path=arguments.get("photo_path"),
            bot_token=tg_token,
            chat_id=tg_chat,
            proxy=tg_proxy
        )
    elif name == "create_folder":
        return tool_create_folder(
            folder_name=arguments.get("folder_name", ""),
            parent_folder=arguments.get("parent_folder", "desktop")
        )
    elif name == "delete_file":
        return tool_delete_file(
            filename=arguments.get("filename", ""),
            folder=arguments.get("folder", "desktop")
        )
    elif name == "read_file":
        return tool_read_file(
            filename=arguments.get("filename", ""),
            folder=arguments.get("folder", "desktop"),
            file_path=arguments.get("file_path", ""),
        )
    elif name == "organize_files":
        return tool_organize_files(
            pattern=arguments.get("pattern", "pdf"),
            target_folder=arguments.get("target_folder", "PDF_Belgeleri"),
            folder=arguments.get("folder", "desktop")
        )
    elif name == "open_application":
        return tool_open_app(
            app_name=arguments.get("app_name", "")
        )
    elif name == "presentation_control":
        return tool_presentation_control(
            action=arguments.get("action", "slide_next")
        )
    elif name == "arrange_desktop_icons":
        return tool_arrange_desktop_icons(
            target=arguments.get("target", "folders"),
            region=arguments.get("region", "center"),
            layout=arguments.get("layout", "horizontal"),
            position=arguments.get("position", "center"),
            names=arguments.get("names"),
            sort_by=arguments.get("sort_by", "visual"),
            left_target=arguments.get("left_target", ""),
            right_target=arguments.get("right_target", ""),
        )
    return {"status": "error", "message": f"Bilinmeyen arac: {name}"}
