"""Exercise the production update UI with two isolated Chromium release workers."""
import argparse
import functools
import json
import os
import re
import threading
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlsplit

from playwright.sync_api import sync_playwright
from browser_records import READ_DB

parser = argparse.ArgumentParser()
parser.add_argument("--browser", required=True)
parser.add_argument("--web-dir", type=Path, required=True)
parser.add_argument("--output", type=Path, required=True)
args = parser.parse_args()
output = args.output.resolve()
output.mkdir(parents=True, exist_ok=True)
os.environ["TEMP"] = os.environ["TMP"] = str(output)
web = args.web_dir.resolve()
original = (web / "app_offline.js").read_text(encoding="utf-8")
# Force a new worker and keep the lock on screen long enough to examine it.
# The asset list/integrity and the real busy/apply implementation stay intact.
version = re.search(r'const VERSION = "([^"]+)";', original)[1]
candidate = original.replace(f'const VERSION = "{version}";',
                             f'const VERSION = "{version}-fixture";', 1)
candidate = candidate.replace("const windows = await self.clients.matchAll",
    "await new Promise(resolve => setTimeout(resolve, 1400));\n    const windows = await self.clients.matchAll", 1)
stage = {"candidate": False}

class Preview(SimpleHTTPRequestHandler):
    def log_message(self, *unused):
        pass

    def do_GET(self):
        if urlsplit(self.path).path == "/app_offline.js":
            script = (candidate if stage["candidate"] else original).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/javascript; charset=utf-8")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Length", str(len(script)))
            self.end_headers()
            self.wfile.write(script)
        else:
            super().do_GET()

with ThreadingHTTPServer(("127.0.0.1", 0),
        functools.partial(Preview, directory=str(web))) as server:
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        with sync_playwright() as pw:
            browser = pw.chromium.launch(executable_path=args.browser, headless=True)
            context = browser.new_context(viewport={"width": 1180, "height": 830},
                                          color_scheme="dark")
            page = context.new_page()
            cdp = context.new_cdp_session(page)
            cdp.send('Emulation.setFocusEmulationEnabled', {'enabled': True})
            errors = []
            page.on("pageerror", lambda error: errors.append(str(error)))
            page.set_default_timeout(20000)
            origin = f"http://127.0.0.1:{server.server_port}/"
            page.goto(origin)
            page.wait_for_function("navigator.serviceWorker.controller != null", timeout=90000)

            def enable_semantics():
                page.wait_for_function("document.querySelector('flt-semantics-placeholder, flt-semantics-host flt-semantics') != null")
                placeholder = page.locator("flt-semantics-placeholder")
                if placeholder.count():
                    placeholder.evaluate("node => node.click()")
                page.add_style_tag(content='flt-semantics-host, flt-semantics-host * { pointer-events:none!important; }')

            def named(name):
                return page.get_by_role("button", name=name, exact=True).or_(
                    page.get_by_text(name, exact=True)).first

            def use(name):
                entry = named(name)
                entry.wait_for()
                b = entry.bounding_box()
                page.mouse.click(b["x"]+b["width"]/2, b["y"]+b["height"]/2)
                page.wait_for_timeout(370)

            def stored_page():
                data = page.evaluate(READ_DB)
                note_id, = data['catalog']['notebooks']
                note = data[f'notebook/{note_id}']
                first_page = data[f"page/{note_id}/{note['pageIds'][0]}"]
                return note_id, first_page

            def draw(x, y):
                named('书写笔').wait_for()
                for i in range(19):
                    cdp.send('Input.dispatchMouseEvent', {
                        'type': 'mousePressed' if i == 0 else 'mouseMoved',
                        'x': x+5*i, 'y': y+5*min(i,18-i), 'button':'left',
                        'buttons':1, 'pointerType':'pen', 'force':0.5,
                    })
                    page.wait_for_timeout(12)
                cdp.send('Input.dispatchMouseEvent', {'type':'mouseReleased',
                    'x':x+90, 'y':y, 'button':'left', 'pointerType':'pen'})

            def drop_text(text, x, y):
                transfer = {'items': [{'mimeType': 'text/plain', 'data': text}],
                            'dragOperationsMask': 1}
                for event in ['dragEnter', 'dragOver', 'drop']:
                    cdp.send('Input.dispatchDragEvent', {'type': event, 'x': x, 'y': y,
                                                         'data': transfer})

            other = context.new_page()
            other.goto(origin)
            page.bring_to_front()
            enable_semantics()
            use("新建笔记")
            page.keyboard.press("Control+a")
            page.keyboard.insert_text("更新验收笔记")
            use("开始写")
            draw(550, 340)
            note_id, empty_page = stored_page()
            assert not empty_page['objects'], 'Fixture stroke auto-saved before the update'
            page.evaluate("window.existingPage = true")
            stage["candidate"] = True
            page.evaluate("async () => { const r = await navigator.serviceWorker.getRegistration(); await r.update(); }")

            panel = page.locator("#note-update")
            ready = page.get_by_text("更新已就绪")
            locked = page.locator("#note-update:modal")
            ready.wait_for(timeout=90000)
            assert panel.count() == 1 and locked.count() == 0
            page.wait_for_timeout(210)
            page.screenshot(path=str(output / "desktop-ready.jpg"), type="jpeg", quality=86)
            page.get_by_role("button", name="稍后").click()
            panel.wait_for(state="hidden")
            assert page.evaluate("window.existingPage") is True
            page.evaluate("window.dispatchEvent(new Event('online'))")
            ready.wait_for()

            # Inject only a save rejection, leaving real editor, storage and worker in place.
            page.evaluate("""() => {
              window.originalUpdateCard = document.querySelector('#note-update');
              window.realSave = window.qingjianFlushBeforeClose;
              window.qingjianFlushBeforeClose = () => Promise.reject(new Error('fixture commit rejection'));
            }""")
            apply = page.get_by_role('button', name='保存并更新', exact=True)
            apply.click()
            page.get_by_text('保存未完成', exact=True).wait_for()
            assert locked.count() == 0 and page.evaluate('window.existingPage') is True
            assert page.evaluate('async () => (await navigator.serviceWorker.getRegistration()).waiting.state') == 'installed'
            assert stored_page() == (note_id, empty_page)
            page.wait_for_timeout(210)
            page.screenshot(path=str(output / 'save-rejected.jpg'), type='jpeg', quality=86)

            # Gate the real save: update must wait even with an installed worker.
            page.evaluate("""() => {
              const barrier = new Promise(resolve => { window.releaseFixtureSave = resolve; });
              window.qingjianFlushBeforeClose = async () => { await barrier; return window.realSave(); };
            }""")
            apply.click()
            locked.wait_for()
            page.get_by_text('正在保存…', exact=True).wait_for()
            assert page.evaluate("window.originalUpdateCard === document.querySelector('#note-update')")
            assert page.locator("#note-update-actions").is_hidden()
            assert page.locator("#note-update-progress").is_visible()
            assert stored_page() == (note_id, empty_page)
            page.wait_for_timeout(210)
            page.screenshot(path=str(output / 'desktop-saving.jpg'), type='jpeg', quality=86)

            # A long localized status on a short viewport should scroll natively.
            page.set_viewport_size({'width': 390, 'height': 320})
            status = page.locator('#note-update-message')
            status.evaluate("node => { node.textContent = '仍在保存。'.repeat(60); node.hidden = false; }")
            bounds = panel.bounding_box()
            assert panel.evaluate('node => node.scrollHeight > node.clientHeight')
            page.mouse.move(bounds['x'] + bounds['width'] / 2, bounds['y'] + 72)
            page.mouse.wheel(0, 180)
            page.wait_for_function("document.querySelector('#note-update').scrollTop > 0")
            page.screenshot(path=str(output / 'mobile-saving-scrolled.jpg'), type='jpeg', quality=86)
            status.evaluate("node => { node.textContent = ''; node.hidden = true; }")
            page.set_viewport_size({'width': 1180, 'height': 830})

            page.keyboard.press("Escape")
            assert locked.count() == 1
            page.wait_for_timeout(450)
            assert stored_page() == (note_id, empty_page), 'Escape reached the editor while the save gate was locked'
            page.keyboard.press('Control+z')
            # Browser drag events can reach document handlers even when
            # a native dialog has made the Flutter canvas inert.
            drop_text('更新锁定时不应插入', 510, 500)
            page.wait_for_timeout(250)
            page.evaluate('window.releaseFixtureSave()')
            page.get_by_text('正在更新…', exact=True).wait_for()
            stored_id, saved_page = stored_page()
            assert stored_id == note_id and len(saved_page['objects']) == 1, [
                o['type'] for o in saved_page['objects']]
            assert saved_page['objects'][0]['type'] == 'ink'
            page.screenshot(path=str(output / 'desktop-applying.jpg'), type='jpeg', quality=86)
            page.get_by_text("还有其他窗口打开").wait_for()
            assert locked.count() == 0 and page.evaluate("window.existingPage") is True
            named('书写笔').wait_for()

            page.set_viewport_size({"width": 390, "height": 740})
            bounds = panel.bounding_box()
            assert bounds["x"] >= 12 and bounds["x"]+bounds["width"] <= 378
            assert panel.evaluate("node => getComputedStyle(node).transitionDuration") == "0.18s, 0.18s"
            page.screenshot(path=str(output / "mobile-busy.jpg"), type="jpeg", quality=86)
            page.emulate_media(color_scheme='light')
            larger = page.add_style_tag(content='''
              #note-update { font-size: 21px !important; }
              #note-update-title { font-size: 24px !important; }
            ''')
            bounds = panel.bounding_box()
            assert bounds['x'] >= 12 and bounds['x'] + bounds['width'] <= 378
            assert bounds['y'] >= 12 and bounds['y'] + bounds['height'] <= 724
            assert apply.is_visible() and page.get_by_role('button', name='稍后').is_visible()
            page.screenshot(path=str(output / 'mobile-large-light.jpg'), type='jpeg', quality=86)
            larger.evaluate('node => node.remove()')
            other.close()
            page.set_viewport_size({"width": 1180, "height": 830})
            with page.expect_navigation(wait_until="domcontentloaded"):
                apply.click()
                locked.wait_for()
            assert page.evaluate("window.existingPage") is None
            page.wait_for_function("(v) => caches.keys().then(keys => keys.some(k => k.endsWith(v+'-fixture')) && !keys.some(k => k.endsWith(v)))", arg=version)
            enable_semantics()
            page.get_by_text("更新验收笔记", exact=False).or_(
                page.locator('[aria-label*="更新验收笔记"]')).first.wait_for()
            context.set_offline(True)
            page.reload(wait_until='networkidle')
            enable_semantics()
            assert stored_page() == (note_id, saved_page)
            tile = page.get_by_role('button', name='更新验收笔记').first
            tile.wait_for()
            b = tile.bounding_box()
            page.mouse.click(b['x']+b['width']/2, b['y']+b['height']/2)
            named('书写笔').wait_for()
            draw(640,450)
            drop_text('更新后恢复拖入', 530, 520)
            page.wait_for_timeout(250)
            if not named('返回笔记库').count():
                use('更多工具')
            use('返回笔记库')
            named('新建笔记').wait_for()
            reopened_id, after = stored_page()
            assert reopened_id == note_id and [o['type'] for o in after['objects']] == ['ink','ink','text']
            assert after['objects'][0] == saved_page['objects'][0]
            assert after['objects'][2]['text'] == '更新后恢复拖入'
            assert not errors, errors
            print(json.dumps({
                "build": json.loads((web / "build-provenance.json").read_text())["source_sha256"],
                "verified": ["non-modal offer and defer", "one native modal blocks editor shortcuts and drag/drop",
                             "save rejection keeps old editor and waiting worker", "activation waits for real persisted ink",
                             "other-window guard stays on current page", "390px large text, retained transitions and native scrolling during save",
                             "controller change reload", "offline reopen retains original ink, accepts another stroke and text drop"],
                "errors": errors,
            }, ensure_ascii=False, indent=2))
            browser.close()
    finally:
        server.shutdown()
