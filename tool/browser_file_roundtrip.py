#!/usr/bin/env python3
"""Verify real Web file-picker import and PDF/native download roundtrips."""

from __future__ import annotations

import argparse
import functools
import hashlib
import json
import shutil
import subprocess
import threading
import time
import traceback
import zipfile
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

import fitz
from PIL import Image
from playwright.sync_api import sync_playwright
from browser_records import READ_DB
from pypdf import PdfReader




def sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def read_native(path: Path) -> tuple[dict, dict]:
    with zipfile.ZipFile(path) as archive:
        assert archive.testzip() is None, "Native ZIP CRC failure"
        manifest = json.loads(archive.read("manifest.json"))
        assert manifest["format"] == "lightweight-notes-document"
        for name, entry in manifest["files"].items():
            payload = archive.read(name)
            assert len(payload) == entry["size"], name
            assert hashlib.sha256(payload).hexdigest() == entry["sha256"], name
        notes = [name for name in archive.namelist() if name.startswith("notebooks/")]
        assert len(notes) == 1, notes
        return json.loads(archive.read(notes[0])), manifest


def page_content(pages: list[dict]) -> list[dict]:
    """Import intentionally remaps identities, while preserving content."""
    result = json.loads(json.dumps(pages))
    for page in result:
        page.pop("id")
        for obj in page["objects"]:
            obj.pop("id")
    return result


def notebook_records(records: dict) -> tuple[dict, list[dict]]:
    ids = records.get("catalog", {}).get("notebooks", [])
    assert len(ids) == 1, ids
    note = records[f"notebook/{ids[0]}"]
    return note, [records[f"page/{ids[0]}/{pid}"] for pid in note["pageIds"]]


class QuietHandler(SimpleHTTPRequestHandler):
    def log_message(self, *unused):
        pass


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--browser", required=True)
    parser.add_argument("--web-dir", type=Path, default=Path("build/web"))
    parser.add_argument("--input", type=Path, default=Path(
        "artifacts/reports/verification/0.3.0/browser/browser-roundtrip.dlnote"))
    parser.add_argument("--output", type=Path, default=Path(
        "artifacts/reports/verification/0.3.0/browser-files"))
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    provenance = json.loads((args.web_dir / "build-provenance.json").read_text())
    original, original_manifest = read_native(args.input)
    expected_pages = original["pages"]
    assert len(expected_pages) == 4
    assert sum(bool(p.get("automaticBlank")) for p in expected_pages) == 2
    content_pages = [p for p in expected_pages if p["objects"] or p["background"]["kind"] in ("pdf", "image")]
    assert len(content_pages) == 2
    report = {
        "application_version": provenance["application_version"],
        "source_sha256": provenance["source_sha256"],
        "main_dart_js_sha256": sha256(args.web_dir / "main.dart.js"),
        "scope": "Isolated Chromium, real mouse input, real file chooser and downloads; not device hardware",
        "input": {"file": str(args.input), "bytes": args.input.stat().st_size,
                  "sha256": sha256(args.input), "manifest": original_manifest},
        "checks": [], "clicks": [], "page_errors": [],
    }

    def record(name: str, details: dict) -> None:
        report["checks"].append({"name": name, "passed": True, "details": details})
        print(name, json.dumps(details, ensure_ascii=False), flush=True)

    server = ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(
        QuietHandler, directory=str(args.web_dir.resolve())))
    threading.Thread(target=server.serve_forever, daemon=True).start()
    url = f"http://127.0.0.1:{server.server_port}/"
    try:
        with sync_playwright() as pw:
            browser = pw.chromium.launch(executable_path=args.browser, headless=True,
                args=["--disable-dev-shm-usage", "--no-sandbox", "--enable-unsafe-swiftshader"])
            report["browser"] = browser.version
            context = browser.new_context(viewport={"width": 1280, "height": 900},
                device_scale_factor=1, accept_downloads=True)
            page = context.new_page()
            page.set_default_timeout(12000)
            page.on("pageerror", lambda error: report["page_errors"].append(str(error)))

            def capture(name: str) -> None:
                page.screenshot(path=str(args.output / f"{name}.png"))
                (args.output / f"{name}.html").write_text(page.content(), encoding="utf-8")

            def control(name: str):
                quoted = json.dumps(name, ensure_ascii=False)
                target = page.get_by_role("button", name=name, exact=True)
                for role in ("menuitem", "checkbox", "switch"):
                    target = target.or_(page.get_by_role(role, name=name, exact=True))
                return target.or_(page.locator(f'[role="group"][aria-label={quoted}]')).or_(
                    page.get_by_text(name, exact=True)).first

            def click(name: str) -> None:
                target = control(name)
                target.wait_for(state="visible")
                assert target.is_enabled(), name
                previous, stable = None, 0
                for _ in range(25):
                    box = target.bounding_box()
                    if box and previous and all(abs(box[k] - previous[k]) < .1 for k in box):
                        stable += 1
                        if stable >= 3:
                            break
                    else:
                        stable = 0
                    previous = box
                    page.wait_for_timeout(40)
                assert box and stable >= 3 and box["width"] > 0 and box["height"] > 0, (name, box)
                x, y = box["x"] + box["width"] / 2, box["y"] + box["height"] / 2
                assert 0 <= x < 1280 and 0 <= y < 900, (name, box)
                report["clicks"].append({"name": name, "bounds": box,
                    "hit_element": page.evaluate("([x,y]) => { const e=document.elementFromPoint(x,y); return e ? {tag:e.tagName,id:e.id,role:e.getAttribute('role')} : null; }", [x, y])})
                page.mouse.click(x, y)

            def wait_saved():
                deadline = time.monotonic() + 15
                while time.monotonic() < deadline:
                    records = page.evaluate(READ_DB)
                    if len(records.get("catalog", {}).get("notebooks", [])) == 1:
                        note, pages = notebook_records(records)
                        if len(pages) == len(expected_pages):
                            return records, note, pages
                    page.wait_for_timeout(80)
                raise AssertionError("Imported notebook did not become durable")

            try:
                page.goto(url, wait_until="networkidle", timeout=45000)
                # Enable accessibility inspection; application actions below use real mouse input.
                page.locator("flt-semantics-placeholder").evaluate("e => e.click()")
                control("新建笔记").wait_for()
                capture("library-before-import")
                click("导入")
                control("导入原生笔记").wait_for()
                capture("import-menu")
                with page.expect_file_chooser() as choosing:
                    click("导入原生笔记")
                chooser = choosing.value
                assert not chooser.is_multiple()
                chooser.set_files(str(args.input.resolve()))
                control("更多工具").wait_for(timeout=30000)
                records, imported, imported_pages = wait_saved()
                assert page_content(imported_pages) == page_content(expected_pages)
                assert imported["id"] != original["id"]
                assert set(p["id"] for p in imported_pages).isdisjoint(p["id"] for p in expected_pages)
                (args.output / "imported-db.json").write_text(json.dumps(records, ensure_ascii=False, indent=2))
                capture("imported-note")
                record("native_file_chooser_import", {"pages": len(imported_pages),
                    "automatic_blank_pages": sum(bool(p.get("automaticBlank")) for p in imported_pages),
                    "objects_by_page": [len(p["objects"]) for p in imported_pages],
                    "content_preserved": True, "new_identities": True})

                click("更多工具")
                control("导出 PDF / 图片").wait_for()
                click("导出 PDF / 图片")
                control("导出笔记").wait_for()
                page.get_by_text("导出范围\n整本（2 页内容）", exact=True).wait_for()
                capture("pdf-export-dialog")
                with page.expect_download(timeout=90000) as downloading:
                    click("导出")
                pdf_download = downloading.value
                assert pdf_download.suggested_filename.endswith(".pdf")
                pdf = args.output / "imported-note.pdf"
                pdf_download.save_as(str(pdf))
                reader = PdfReader(pdf, strict=True)
                assert len(reader.pages) == 2, len(reader.pages)
                page_sizes = [[float(p.mediabox.width), float(p.mediabox.height)] for p in reader.pages]
                assert page_sizes == [[p["width"], p["height"]] for p in content_pages]
                text = "\n".join(p.extract_text() for p in reader.pages)
                assert "连续画布与本地恢复" in "".join(text.split()), text
                (args.output / "pdf-text.txt").write_text(text, encoding="utf-8")
                renderer = shutil.which("pdftoppm")
                assert renderer, "Poppler pdftoppm is required for visual validation"
                subprocess.run([renderer, "-r", "96", "-png", str(pdf), str(args.output / "pdf-page")],
                    check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=40)
                pngs = sorted(args.output.glob("pdf-page-*.png"))
                assert len(pngs) == 2, pngs
                dark_pixels = []
                for png in pngs:
                    with Image.open(png) as rendered:
                        count = sum(min(pixel) < 150 for pixel in rendered.convert("RGB").getdata())
                    assert count > 100, (png, count)
                    dark_pixels.append(count)
                with fitz.open(pdf) as document:
                    paths_by_page = [len(p.get_drawings()) for p in document]
                    assert all(n > 0 for n in paths_by_page), paths_by_page
                record("pdf_download_filters_blank_pages", {"pages": 2, "bytes": pdf.stat().st_size,
                    "sha256": sha256(pdf), "page_sizes": page_sizes,
                    "chinese_text_preserved": True, "dark_pixels_at_96_dpi": dark_pixels,
                    "vector_paths_by_page": paths_by_page})

                control("更多工具").wait_for()
                click("更多工具")
                control("导出原生笔记").wait_for()
                with page.expect_download(timeout=30000) as downloading:
                    click("导出原生笔记")
                native = args.output / "reexported-note.dlnote"
                downloading.value.save_as(str(native))
                reexported, manifest = read_native(native)
                assert reexported["pages"] == imported_pages
                assert page_content(reexported["pages"]) == page_content(expected_pages)
                assert reexported["title"] == original["title"]
                capture("after-exports")
                record("native_reexport_preserves_full_structure", {"pages": len(reexported["pages"]),
                    "automatic_blank_pages": sum(bool(p.get("automaticBlank")) for p in reexported["pages"]),
                    "bytes": native.stat().st_size, "sha256": sha256(native),
                    "manifest": manifest, "imported_ids_and_content_preserved": True})
                assert not report["page_errors"], report["page_errors"]
                report["status"] = "passed"
            except Exception as error:
                report["status"] = "failed"
                report["failure"] = str(error)
                capture("failure")
                traceback.print_exc()
            finally:
                (args.output / "file-roundtrip-report.json").write_text(
                    json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
                browser.close()
    finally:
        server.shutdown()
        server.server_close()
    print(json.dumps({"status": report["status"], "checks": len(report["checks"])}), flush=True)
    return 0 if report["status"] == "passed" else 1


if __name__ == "__main__":
    raise SystemExit(main())
