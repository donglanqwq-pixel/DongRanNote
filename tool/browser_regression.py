"""Exercise a real, isolated browser against the exact local Flutter Web build."""
import argparse
import functools
import hashlib
import json
import re
import threading
import time
import traceback
import zipfile
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from playwright.sync_api import sync_playwright
from browser_records import READ_DB

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--web-dir', type=Path, default=Path('build/web'))
parser.add_argument('--output', type=Path, default=Path('artifacts/reports/verification/0.3.0/browser'))
parser.add_argument('--browser', required=True)
args = parser.parse_args()
args.output.mkdir(parents=True, exist_ok=True)
provenance = json.loads((args.web_dir / 'build-provenance.json').read_text())

class Handler(SimpleHTTPRequestHandler):
    def log_message(self, *unused):
        pass

server = ThreadingHTTPServer(('127.0.0.1', 0), functools.partial(Handler, directory=str(args.web_dir.resolve())))
threading.Thread(target=server.serve_forever, daemon=True).start()
url = f'http://127.0.0.1:{server.server_port}/'
report = {
    'application_version': provenance['application_version'],
    'source_sha256': provenance['source_sha256'],
    'scope': 'Linux Chromium with software rendering; not iPad Safari or Pencil hardware',
    'checks': [], 'page_errors': [],
}

def record(name, details):
    report['checks'].append({'name': name, 'passed': True, 'details': details})
    print(name, json.dumps(details, ensure_ascii=False), flush=True)

with sync_playwright() as pw:
    browser = pw.chromium.launch(executable_path=args.browser, headless=True,
        args=['--disable-dev-shm-usage', '--no-sandbox', '--enable-unsafe-swiftshader'])
    report['browser'] = browser.version
    ctx = browser.new_context(viewport={'width': 1280, 'height': 900}, device_scale_factor=1,
                              accept_downloads=True)
    page = ctx.new_page()
    def prepare(p):
        p.set_default_timeout(10000)
        p.on('pageerror', lambda error: report['page_errors'].append(str(error)))
        p.goto(url, wait_until='networkidle', timeout=45000)
        p.locator('flt-semantics-placeholder').evaluate('(element) => element.click()')
        p.get_by_role('button', name='新建笔记', exact=True).wait_for()
    def control(name, p=None):
        p = p or page
        quoted = json.dumps(name, ensure_ascii=False)
        return p.locator(f'[role="button"][aria-label={quoted}], [aria-label={quoted}] [role="button"], [role="menuitem"][aria-label={quoted}]').or_(p.get_by_role('button', name=name, exact=True)).or_(p.get_by_role('menuitem', name=name, exact=True)).or_(p.locator(f'[role="group"][aria-label^={quoted}]')).or_(p.get_by_role('checkbox', name=name, exact=True)).or_(p.get_by_role('switch', name=name, exact=True)).or_(p.get_by_text(name, exact=True)).first
    def click(name, p=None):
        p = p or page
        target = control(name, p)
        target.wait_for(state='visible')
        assert target.is_enabled(), name
        # Flutter's Slider OverlayPortal creates a transparent semantics leaf
        # that confuses locator actionability in this SDK. Send real mouse input
        # to the observed, stable visual control bounds, then verify app state.
        previous = target.bounding_box()
        for attempt in range(20):
            p.wait_for_timeout(40)
            current = target.bounding_box()
            if current == previous:
                break
            previous = current
        assert current and current['width'] > 0 and current['height'] > 0, name
        p.mouse.click(current['x'] + current['width'] / 2, current['y'] + current['height'] / 2)
    def data(p=None):
        return (p or page).evaluate(READ_DB)
    def note_pages(records):
        catalog = records['catalog']
        nid = catalog['notebooks'][0]
        note = records[f'notebook/{nid}']
        return [records[f'page/{nid}/{pid}'] for pid in note['pageIds']]
    def saved(predicate, p=None):
        p = p or page
        deadline = time.monotonic() + 12
        while time.monotonic() < deadline:
            state = data(p)
            if predicate(state):
                return state
            p.wait_for_timeout(80)
        raise AssertionError('Expected durable IndexedDB state did not arrive')
    def capture(name, p=None):
        (p or page).screenshot(path=str(args.output / f'{name}.png'))
    def open_tools():
        if not control('文件').is_visible():
            click('更多工具')
        click('文件')
    def add_text(value, p=None):
        p = p or page
        if not control('插入文字', p).is_visible():
            click('更多工具', p)
        click('插入文字', p)
        p.get_by_placeholder('写点什么…').fill(value)
        # Exercise the pointer path as well as the persistent document state.
        click('完成', p)
        control('复制到笔记内剪贴板', p).wait_for()
    def draw(points, p=None):
        p = p or page
        p.mouse.move(*points[0])
        p.mouse.down()
        for point in points[1:]:
            p.mouse.move(*point, steps=5)
        p.mouse.up()
    def reveal_toolbar_control(name):
        # Narrow toolbars intentionally scroll whole 44px cells. Flutter's
        # canvas clipping is not represented by DOM locator visibility.
        width, height = page.viewport_size.values()
        for _ in range(10):
            box = control(name).bounding_box()
            if box and box['x'] >= 0 and box['x'] + box['width'] <= width and box['y'] >= 0 and box['y'] + box['height'] <= height:
                return box
            assert box, name
            page.mouse.move(width / 2, min(height - 30, max(30, box['y'] + box['height'] / 2)))
            page.mouse.wheel(300 if box['x'] > width else -300, 0)
            page.wait_for_timeout(80)
        raise AssertionError(('toolbar control unreachable by scrolling', name, box))
    try:
        prepare(page)
        capture('library')
        click('新建笔记')
        page.get_by_role('textbox').fill('浏览器回归 0.3')
        page.get_by_role('textbox').press('Enter')
        control('更多工具').wait_for()
        for label in ['返回笔记库', '撤销', '重做', '书写笔',
                      '橡皮擦', '圈选', '调笔', '更多工具']:
            assert page.get_by_role('button', name=label, exact=True).count() == 1, label
        record('startup_and_accessible_toolbar', {'named_buttons': 8})
        draw([(430, 250), (450, 240), (480, 320), (530, 245), (560, 310), (610, 250)])
        state = saved(lambda s: len(note_pages(s)[0]['objects']) == 1)
        pages = note_pages(state)
        assert len(pages) == 3 and sum(p.get('automaticBlank', False) for p in pages) == 2
        assert pages[0]['objects'][0]['type'] == 'ink'
        record('handwriting_and_automatic_tail', {'pages': 3, 'automatic_blank_pages': 2})
        click('撤销')
        saved(lambda s: not note_pages(s)[0]['objects'])
        click('重做')
        saved(lambda s: len(note_pages(s)[0]['objects']) == 1)
        record('undo_redo_persistence', {'restored_ink': 1})
        add_text('连续画布与本地恢复')
        state = saved(lambda s: len(note_pages(s)[0]['objects']) == 2)
        assert any(o.get('text') == '连续画布与本地恢复' for o in note_pages(state)[0]['objects'])
        capture('selected-text')
        record('modal_handoff_and_chinese_text', {'mouse_confirmation': True})
        click('取消选择')
        page.mouse.move(940, 500)
        # The page fits the full viewport width; a fixed 650px scroll remains
        # on page one on wide screens. Scroll one observed paper height.
        first_page = note_pages(state)[0]
        page.mouse.wheel(0, first_page['height'] * 1280 / first_page['width'])
        page.wait_for_timeout(250)
        click('书写笔')
        draw([(470, 540), (510, 580), (560, 525), (610, 580)])
        state = saved(lambda s: len(note_pages(s)) == 4)
        pages = note_pages(state)
        assert len(pages[1]['objects']) == 1 and not pages[1].get('automaticBlank', False)
        assert sum(p.get('automaticBlank', False) for p in pages) == 2
        capture('continuous-pages')
        record('continuous_scroll_and_tail_extension', {'pages': 4, 'used_pages': 2})
        handle = page.locator('[aria-description="拖动到画布任意位置"]')
        before = handle.bounding_box()
        page.mouse.move(before['x'] + 12, before['y'] + 20)
        page.mouse.down()
        page.mouse.move(before['x'] + 132, before['y'] + 180, steps=12)
        page.mouse.up()
        state = saved(lambda s: s['catalog'].get('settings', {}).get('toolbarY', 0) > 0)
        position = {k: state['catalog']['settings'][k] for k in ['toolbarX', 'toolbarY']}
        if not control('收起工具栏').is_visible():
            click('更多工具')
        click('收起工具栏')
        control('展开工具栏').wait_for()
        assert control('更多工具').count() == 0
        click('展开工具栏')
        control('更多工具').wait_for()
        record('toolbar_drag_hide_restore', position)
        open_tools()
        with page.expect_download() as downloading:
            click('导出可编辑笔记')
        download = downloading.value
        native = args.output / 'browser-roundtrip.dlnote'
        download.save_as(str(native))
        with zipfile.ZipFile(native) as archive:
            assert 'manifest.json' in archive.namelist()
            manifest = json.loads(archive.read('manifest.json'))
            for filename, entry in manifest['files'].items():
                payload = archive.read(filename)
                assert len(payload) == entry['size']
                assert hashlib.sha256(payload).hexdigest() == entry['sha256']
        record('native_export_download', {'bytes': native.stat().st_size, 'manifest': manifest})
        # The service worker must really control this document before going offline.
        page.evaluate('() => navigator.serviceWorker.ready.then(() => true)')
        page.wait_for_function('navigator.serviceWorker.controller !== null', timeout=30000)
        page.reload(wait_until='networkidle')
        page.locator('flt-semantics-placeholder').evaluate('(element) => element.click()')
        click('浏览器回归 0.3')
        control('更多工具').wait_for()
        state = data()
        assert len(note_pages(state)) == 4
        assert state['catalog']['settings']['toolbarY'] == position['toolbarY']
        assert len(note_pages(state)[0]['objects']) == 2
        record('reload_restores_notes_and_preferences', {'pages': 4, 'first_page_objects': 2})
        ctx.set_offline(True)
        page.reload(wait_until='domcontentloaded')
        page.locator('flt-semantics-placeholder').evaluate('(element) => element.click()')
        click('浏览器回归 0.3')
        control('更多工具').wait_for()
        assert len(note_pages(data())[1]['objects']) == 1
        capture('offline-reopen')
        ctx.set_offline(False)
        record('actual_offline_reopen', {'service_worker_controlled': True})
        page.set_viewport_size({'width': 390, 'height': 844})
        page.wait_for_timeout(350)  # Complete the 220 ms toolbar reflow.
        control('更多工具').wait_for()
        for name in ['返回笔记库', '更多工具']:
            box = reveal_toolbar_control(name)
            assert box and box['x'] >= 0 and box['x'] + box['width'] <= 390, (name, box)
        assert page.evaluate('document.documentElement.scrollWidth <= innerWidth')
        capture('phone')
        page.set_viewport_size({'width': 844, 'height': 390})
        page.wait_for_timeout(350)
        control('更多工具').wait_for()
        for name in ['返回笔记库', '更多工具']:
            box = reveal_toolbar_control(name)
            assert box and box['y'] >= 0 and box['y'] + box['height'] <= 390, (name, box)
        capture('phone-landscape')
        page.set_viewport_size({'width': 1280, 'height': 900})
        record('phone_and_landscape_layout', {'sizes': ['390x844', '844x390']})
        # A second repository instance stays deliberately stale while A commits.
        other = ctx.new_page()
        prepare(other)
        click('浏览器回归 0.3', other)
        control('更多工具', other).wait_for()
        page.reload(wait_until='networkidle')
        page.locator('flt-semantics-placeholder').evaluate('(element) => element.click()')
        click('浏览器回归 0.3')
        add_text('标签页 A 已确认保存')
        state = saved(lambda s: any(o.get('text') == '标签页 A 已确认保存' for o in note_pages(s)[0]['objects']))
        before = note_pages(state)
        click('书写笔', other)
        draw([(700, 480), (740, 540), (790, 490)], other)
        other.locator('[aria-label^="当前修改尚未保存"]').wait_for()
        assert note_pages(data(other)) == before
        with other.expect_download() as downloading:
            click('导出当前编辑', other)
        rescued = args.output / 'conflict-rescue.dlnote'
        downloading.value.save_as(str(rescued))
        assert zipfile.is_zipfile(rescued)
        capture('stale-tab-conflict', other)
        record('two_tab_conflict_and_rescue', {'durable_winner_preserved': True, 'rescue_bytes': rescued.stat().st_size})
        other.close()
        assert not report['page_errors'], report['page_errors']
        report['status'] = 'passed'
    except Exception as error:
        report['status'] = 'failed'
        report['failure'] = str(error)
        try:
            capture('failure')
            (args.output / 'failure.html').write_text(page.locator('body').inner_html())
            for i, open_page in enumerate(ctx.pages):
                capture(f'failure-tab-{i}', open_page)
                (args.output / f'failure-tab-{i}.html').write_text(open_page.locator('body').inner_html())
            (args.output / 'failure-db.json').write_text(json.dumps(data(), ensure_ascii=False, indent=2))
        except Exception:
            pass
        traceback.print_exc()
    finally:
        (args.output / 'browser-report.json').write_text(json.dumps(report, ensure_ascii=False, indent=2) + '\n')
        browser.close()
server.shutdown()
server.server_close()
print(json.dumps({'status': report['status'], 'checks': len(report['checks'])}), flush=True)
if report['status'] != 'passed':
    raise SystemExit(1)
