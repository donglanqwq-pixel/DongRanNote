#!/usr/bin/env python3
"""Restore a real automatic snapshot and reopen it after a browser reload."""

from __future__ import annotations

import argparse
import functools
import json
import re
import threading
from datetime import datetime, timedelta, timezone
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

from playwright.sync_api import TimeoutError as BrowserTimeout, expect, sync_playwright

from browser_records import READ_DB


class QuietHandler(SimpleHTTPRequestHandler):
    def log_message(self, *unused):
        pass


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--browser", required=True)
    parser.add_argument("--web-dir", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    args.output.parent.mkdir(parents=True, exist_ok=True)
    provenance = json.loads((args.web_dir / "build-provenance.json").read_text())
    report = {
        "source": provenance["source_sha256"],
        "checks": [],
        "errors": [],
        "passed": False,
    }
    root = args.web_dir.resolve()
    with ThreadingHTTPServer(
        ("127.0.0.1", 0), functools.partial(QuietHandler, directory=str(root))
    ) as server:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            with sync_playwright() as pw:
                browser = pw.chromium.launch(executable_path=args.browser, headless=True)
                context = browser.new_context(
                    viewport={"width": 1366, "height": 900},
                    timezone_id="UTC",
                    service_workers="block",
                )
                page = context.new_page()
                page.set_default_timeout(15000)
                page.on("pageerror", lambda error: report["errors"].append(str(error)))
                title = "浏览器快照验收"
                base = datetime(2026, 11, 18, 0, 0, tzinfo=timezone.utc)
                library = "新建笔记"

                def label(value):
                    quoted = json.dumps(value, ensure_ascii=False)
                    return page.get_by_role("button", name=value, exact=True).or_(
                        page.locator(f"[aria-label={quoted}]")).or_(
                        page.get_by_text(value, exact=True)).first

                def click(value):
                    control = label(value)
                    control.wait_for()
                    expect(control).to_be_enabled()
                    box = control.bounding_box()
                    assert box is not None, value
                    page.mouse.click(box["x"] + box["width"] / 2, box["y"] + box["height"] / 2)
                    page.wait_for_timeout(300)

                def activate_library_semantics():
                    page.locator("flt-semantics-placeholder").evaluate("(e) => e.click()")
                    label(library).wait_for()

                def draw(y):
                    label("书写笔").wait_for()
                    page.mouse.move(550, y)
                    page.mouse.down()
                    page.mouse.move(595, y + 25, steps=10)
                    page.mouse.move(645, y + 8, steps=10)
                    page.mouse.up()

                def leave():
                    if not label("返回笔记库").count():
                        click("更多工具")
                    click("返回笔记库")
                    label(library).wait_for()

                def durable():
                    data = page.evaluate(READ_DB)
                    (note_id,) = data["catalog"]["notebooks"]
                    note = data[f"notebook/{note_id}"]
                    return note_id, [data[f"page/{note_id}/{i}"] for i in note["pageIds"]]

                def note_center():
                    # While the hover menu is exposed, the tile has children
                    # and its semantic node becomes a group instead of a button.
                    name = re.compile(r'^' + re.escape(title) + r'(?:\s|$)')
                    tile = page.get_by_role("button", name=name).or_(
                        page.get_by_role("group", name=name)).first
                    try:
                        tile.wait_for()
                    except BrowserTimeout:
                        page.screenshot(path=str(args.output.with_name('note-missing.jpg')),
                                        type='jpeg', quality=82)
                        args.output.with_name('note-missing.yml').write_text(
                            page.locator('body').aria_snapshot(), encoding='utf-8')
                        raise
                    box = tile.bounding_box()
                    assert box is not None
                    return box["x"] + box["width"] / 2, box["y"] + box["height"] / 2

                def open_note():
                    page.mouse.click(*note_center())
                    label("书写笔").wait_for()
                    page.wait_for_timeout(300)

                def show_history():
                    # The three-dot button appears only over the note card.
                    page.mouse.move(*note_center())
                    click("笔记操作")
                    menu = label("重命名")
                    box = menu.bounding_box()
                    assert box is not None and box["width"] >= 159, box
                    if "connected_command_menu_minimum_width" not in report["checks"]:
                        page.screenshot(
                            path=str(args.output.with_name("command-menu.jpg")),
                            type="jpeg", quality=85,
                        )
                        report["checks"].append("connected_command_menu_minimum_width")
                    click("快照")

                def snapshot_label(timestamp):
                    dialog = page.get_by_role("dialog")
                    # The version list groups dates and shows minute precision.
                    # The complete timestamp belongs to the selected preview.
                    time = timestamp.split(" ")[-1][:5]
                    return dialog.get_by_text(time, exact=True).or_(
                        dialog.get_by_text(timestamp[:-3], exact=True)).first

                def restore(timestamp):
                    row = snapshot_label(timestamp)
                    row.wait_for()
                    box = row.bounding_box()
                    assert box is not None
                    page.mouse.click(box["x"] + box["width"] / 2, box["y"] + box["height"] / 2)
                    click("快照操作")
                    click("恢复至此")
                    label("已恢复到此版本").wait_for()
                    click("关闭快照")
                    page.get_by_role("dialog", name="自动快照").wait_for(state="hidden")

                page.clock.set_fixed_time(base)
                page.goto(f"http://127.0.0.1:{server.server_port}/", wait_until="networkidle")
                activate_library_semantics()
                click(library)
                page.keyboard.press("Control+a")
                page.keyboard.insert_text(title)
                click("开始写")
                page.clock.set_fixed_time(base + timedelta(minutes=20))
                draw(370)
                leave()
                first_id, first_pages = durable()
                assert len(first_pages[0]["objects"]) == 1
                report["checks"].append("first_saved_ink")

                page.clock.set_fixed_time(base + timedelta(minutes=25))
                open_note()
                draw(430)
                leave()
                second_id, second_pages = durable()
                assert second_id == first_id and len(second_pages[0]["objects"]) == 2
                report["checks"].append("second_saved_ink_within_snapshot_interval")

                page.clock.set_fixed_time(base + timedelta(minutes=26))
                show_history()
                snapshot_label("2026.11.18 00:20:00").wait_for()
                assert not snapshot_label("2026.11.18 00:25:00").count()
                page.screenshot(
                    path=str(args.output.with_name("snapshot-list.jpg")),
                    type="jpeg",
                    quality=82,
                )
                restore("2026.11.18 00:20:00")
                for _ in range(25):
                    if durable() == (first_id, first_pages):
                        break
                    page.wait_for_timeout(120)
                assert durable() == (first_id, first_pages)
                report["checks"].append("automatic_snapshot_restored_original_page_and_ink")

                open_note()
                leave()
                page.reload(wait_until="networkidle")
                activate_library_semantics()
                open_note()
                leave()
                assert durable() == (first_id, first_pages)
                report["checks"].append("restored_note_reopened_before_and_after_reload")

                show_history()
                restore("2026.11.18 00:26:00")
                for _ in range(25):
                    if durable() == (second_id, second_pages):
                        break
                    page.wait_for_timeout(120)
                assert durable() == (second_id, second_pages)
                report["checks"].append("pre_restore_version_remains_recoverable")
                assert not report["errors"]
                report["passed"] = True
        except Exception as error:
            report["failure"] = str(error)
            raise
        finally:
            server.shutdown()
            args.output.write_text(
                json.dumps(report, ensure_ascii=False, indent=2),
                encoding="utf-8",
            )
            print(json.dumps(report, ensure_ascii=False), flush=True)


if __name__ == "__main__":
    main()
