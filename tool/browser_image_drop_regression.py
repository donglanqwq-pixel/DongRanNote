"""Relay Chromium-generated image drag data between two isolated tabs."""
import argparse
import functools
import json
import os
import struct
import threading
import zlib
from http.server import BaseHTTPRequestHandler, SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

from browser_records import READ_DB
from playwright.sync_api import sync_playwright

parser = argparse.ArgumentParser()
parser.add_argument('--browser', required=True)
parser.add_argument('--web-dir', required=True, type=Path)
parser.add_argument('--output', required=True, type=Path)
args = parser.parse_args()
result = args.output.resolve()
out = result.parent
out.mkdir(parents=True, exist_ok=True)
os.environ["TEMP"] = os.environ["TMP"] = str(out)
web = args.web_dir.resolve()
report = {
    "build": json.loads((web / "build-provenance.json").read_text())["source_sha256"],
    "errors": [],
    "checks": [],
}

def chunk(name, payload):
    return struct.pack(">I", len(payload)) + name + payload + struct.pack(">I", zlib.crc32(name + payload))

width, height = 72, 48
image = b"\x89PNG\r\n\x1a\n"
image += chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
image += chunk(b"IDAT", zlib.compress((b"\0" + b"\x56\x9a\xec" * width) * height))
image += chunk(b"IEND", b"")
fetches = []

class Quiet(SimpleHTTPRequestHandler):
    def log_message(self, *unused):
        pass

class Source(BaseHTTPRequestHandler):
    def log_message(self, *unused):
        pass

    def do_GET(self):
        if self.path in ("/allowed", "/denied"):
            name = self.path[1:]
            body = f'<body style="margin:0"><img draggable="true" src="/{name}.png"></body>'.encode()
            mime = "text/html"
        elif self.path in ("/allowed.png", "/denied.png"):
            fetches.append({"path": self.path, "origin": self.headers.get("Origin")})
            body, mime = image, "image/png"
        else:
            self.send_error(404)
            return
        self.send_response(200)
        if self.path == "/allowed.png":
            self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

with ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(Quiet, directory=str(web))) as app:
    with ThreadingHTTPServer(("127.0.0.1", 0), Source) as origin:
        for server in (app, origin):
            threading.Thread(target=server.serve_forever, daemon=True).start()
        app_url = f"http://127.0.0.1:{app.server_port}/"
        image_url = f"http://127.0.0.1:{origin.server_port}/"
        try:
            with sync_playwright() as pw:
                browser = pw.chromium.launch(executable_path=args.browser, headless=True)
                context = browser.new_context(viewport={"width": 1366, "height": 900}, service_workers="block")
                page = context.new_page()
                page.set_default_timeout(15000)
                page.on("pageerror", lambda e: report["errors"].append(str(e)))
                page.add_init_script("""(() => {
                  window.dragObservations = [];
                  document.addEventListener('drop', e => {
                    const observation = {trusted:e.isTrusted, types:Array.from(e.dataTransfer.types)};
                    setTimeout(() => window.dragObservations.push({...observation, prevented:e.defaultPrevented}), 0);
                  }, {capture:true});
                })()""")
                page.goto(app_url, wait_until="networkidle", timeout=90000)
                page.locator("flt-semantics-placeholder").evaluate("(e) => e.click()")

                def control(name):
                    return page.get_by_role("button", name=name, exact=True).or_(page.get_by_text(name, exact=True)).first

                def click(name):
                    item = control(name)
                    item.wait_for()
                    b = item.bounding_box()
                    assert b, name
                    page.mouse.click(b["x"] + b["width"]/2, b["y"] + b["height"]/2)
                    page.wait_for_timeout(350)

                click("新建笔记")
                page.keyboard.press("Control+a")
                page.keyboard.insert_text("跨站图片拖放验收")
                click("开始写")
                control("书写笔").wait_for()

                source = context.new_page()
                source_cdp = context.new_cdp_session(source)
                target_cdp = context.new_cdp_session(page)
                offers = []
                source_cdp.on("Input.dragIntercepted", lambda event: offers.append(event["data"]))
                source_cdp.send("Input.setInterceptDrags", {"enabled": True})
                for index, name in enumerate(("allowed", "denied"), 1):
                    source.goto(image_url + name, wait_until="load")
                    img = source.locator("img")
                    img.wait_for()
                    img.evaluate("i => i.decode()")
                    b = img.bounding_box()
                    assert b, name
                    source.bring_to_front()
                    x, y = b["x"] + b["width"]/2, b["y"] + b["height"]/2
                    source_cdp.send("Input.dispatchMouseEvent", {"type": "mouseMoved", "x": x, "y": y})
                    source_cdp.send("Input.dispatchMouseEvent", {"type": "mousePressed", "x": x, "y": y, "button": "left", "buttons": 1, "clickCount": 1})
                    for delta in (3, 6, 12, 20):
                        source_cdp.send("Input.dispatchMouseEvent", {"type": "mouseMoved", "x": x + delta, "y": y + 3, "button": "left", "buttons": 1})
                    source.wait_for_timeout(250)
                    assert len(offers) == index, "Chromium did not emit a source drag"
                    payload = offers[-1]
                    assert any(item["mimeType"] == "text/html" and "<img" in item["data"] for item in payload["items"])
                    source_cdp.send("Input.dispatchDragEvent", {"type": "dragCancel", "x": 68, "y": 44, "data": payload})
                    source_cdp.send("Input.dispatchMouseEvent", {"type": "mouseReleased", "x": x + 20, "y": y + 3, "button": "left", "buttons": 0, "clickCount": 1})
                    page.bring_to_front()
                    for event in ("dragEnter", "dragOver", "drop"):
                        target_cdp.send("Input.dispatchDragEvent", {
                            "type": event, "x": 670, "y": 425, "data": payload,
                        })
                    page.wait_for_function("n => window.dragObservations.length === n", arg=index)
                    page.wait_for_timeout(650)
                    observation = page.evaluate("n => window.dragObservations[n]", index - 1)
                    assert observation["trusted"] and observation["prevented"], observation
                    assert page.url == app_url and len(context.pages) == 2
                    assert any(x["path"] == f"/{name}.png" and x["origin"] == app_url.rstrip("/") for x in fetches), fetches
                    if name == "denied":
                        page.get_by_text("图片下载失败，可能受站点跨域限制或网络不可用", exact=False).or_(
                            page.locator('[aria-label*="跨域限制"]')
                        ).first.wait_for()
                    report["checks"].append({"drag": name, **observation})

                source.close()
                if control("返回笔记库").count() == 0:
                    click("更多工具")
                click("返回笔记库")
                control("新建笔记").wait_for()
                data = page.evaluate(READ_DB)
                (note_id,) = data["catalog"]["notebooks"]
                note = data[f"notebook/{note_id}"]
                objects = [o for i in note["pageIds"] for o in data[f"page/{note_id}/{i}"]["objects"]]
                assert [o["type"] for o in objects] == ["image"], [o["type"] for o in objects]
                placed = objects[0]
                assert abs(placed["width"] / placed["height"] - width / height) < 1e-6
                stored = page.evaluate("""key => new Promise((resolve,reject) => {
                  const dbRequest = indexedDB.open('lightweight_notes_v1');
                  dbRequest.onerror = () => reject(dbRequest.error);
                  dbRequest.onsuccess = () => {
                    const db = dbRequest.result;
                    const tx = db.transaction('records','readonly');
                    tx.oncomplete = () => db.close();
                    tx.onerror = () => reject(tx.error);
                    const store = tx.objectStore('records');
                    const root = store.get('catalog');
                    root.onsuccess = () => {
                      const catalog = JSON.parse(new TextDecoder().decode(root.result));
                      const bytes = store.get(catalog.media?.[key] ?? key);
                      bytes.onsuccess = () => resolve(Array.from(new Uint8Array(bytes.result)));
                    };
                  };
                })""", "asset/" + placed["assetId"])
                assert bytes(stored) == image
                report["checks"].append({
                    "persisted_image_objects": len(objects),
                    "original_dimensions": [width, height],
                    "placed_dimensions": [placed["width"], placed["height"]],
                    "original_bytes_unchanged": True,
                })
                context.close()
                browser.close()
            assert not report["errors"], report["errors"]
            report["passed"] = True
        except Exception as error:
            report["failure"] = str(error)
            report["passed"] = False
            raise
        finally:
            report["fetches"] = fetches
            for server in (app, origin):
                server.shutdown()
            result.write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")
