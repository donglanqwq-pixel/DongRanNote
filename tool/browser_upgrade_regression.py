#!/usr/bin/env python3
"""Check a real same-origin offline Web upgrade without clearing user storage."""
from __future__ import annotations

import argparse
import json
import threading
import time
import traceback
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

from playwright.sync_api import sync_playwright
from browser_records import READ_DB


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--browser', required=True)
    parser.add_argument('--old-web', type=Path, required=True)
    parser.add_argument('--web-dir', type=Path, default=Path('build/web'))
    parser.add_argument('--activation', choices=['button', 'after-close'], default='after-close')
    parser.add_argument('--output', type=Path, default=Path('artifacts/reports/verification/0.3.0/browser-upgrade'))
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    active = {'root': args.old_web.resolve()}

    class Handler(SimpleHTTPRequestHandler):
        def __init__(self, *values, **kwargs):
            super().__init__(*values, directory=str(active['root']), **kwargs)

        def log_message(self, *unused):
            pass

        def end_headers(self):
            # Exercise production hosts that keep static HTTP responses fresh.
            # Service-worker update checks revalidate the top-level worker;
            # its installation must also refresh the application assets.
            self.send_header('Cache-Control', 'public, max-age=3600')
            super().end_headers()

    server = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    url = f'http://127.0.0.1:{server.server_port}/'
    report = {
        'old_version': json.loads((args.old_web / 'version.json').read_text()),
        'old_source': json.loads((args.old_web / 'build-provenance.json').read_text())['source_sha256'],
        'new_provenance': json.loads((args.web_dir / 'build-provenance.json').read_text()),
        'activation': args.activation,
        'scope': 'Same browser context, origin, IndexedDB and service-worker storage; no clearing or data injection',
        'checks': [], 'page_errors': [],
    }

    def record(name, details):
        report['checks'].append({'name': name, 'passed': True, 'details': details})
        print(name, json.dumps(details, ensure_ascii=False), flush=True)

    def note(records):
        ids = records['catalog']['notebooks']
        assert len(ids) == 1
        current = records[f'notebook/{ids[0]}']
        return current, [records[f'page/{ids[0]}/{pid}'] for pid in current['pageIds']]

    with sync_playwright() as pw:
        browser = pw.chromium.launch(executable_path=args.browser, headless=True,
            args=['--disable-dev-shm-usage', '--no-sandbox', '--enable-unsafe-swiftshader'])
        context = browser.new_context(viewport={'width': 1280, 'height': 900})
        page = context.new_page()
        report['browser'] = browser.version

        def enable_semantics(p):
            p.wait_for_function("document.querySelector('flt-semantics-placeholder, flt-semantics-host flt-semantics') != null")
            placeholder = p.locator('flt-semantics-placeholder')
            if placeholder.count():
                placeholder.evaluate('(e) => e.click()')
            # Use semantic nodes for naming, but let drawing reach the canvas.
            p.add_style_tag(content='flt-semantics-host, flt-semantics-host * { pointer-events: none!important; }')

        def observe(p):
            p.set_default_timeout(15000)
            p.on('pageerror', lambda e: report['page_errors'].append(str(e)))
            session = context.new_cdp_session(p)
            session.send('Emulation.setFocusEmulationEnabled', {'enabled': True})
            return session

        def click(label, *, exact=True):
            target = page.get_by_role('button', name=label, exact=exact).or_(
                page.locator(f'[role="group"][aria-label^={json.dumps(label, ensure_ascii=False)}]')).or_(
                page.get_by_text(label, exact=True)).first
            target.wait_for(state='visible')
            assert target.is_enabled()
            previous = None
            for _ in range(20):
                box = target.bounding_box()
                if box == previous and box:
                    break
                previous = box
                page.wait_for_timeout(50)
            assert box
            page.mouse.click(box['x'] + box['width'] / 2, box['y'] + box['height'] / 2)

        def draw(session, x, y):
            page.get_by_role('button', name='书写笔', exact=True).wait_for()
            page.wait_for_timeout(370)
            def dispatch(event, dx, dy):
                session.send('Input.dispatchMouseEvent', {
                    'type': event, 'x': x + dx, 'y': y + dy, 'pointerType': 'pen',
                    'button': 'left', 'buttons': int(event != 'mouseReleased'), 'force': 0.5,
                })

            dispatch('mousePressed', 0, 0)
            for i in range(1, 19):
                dispatch('mouseMoved', 5 * i, 6 * min(i, 18 - i))
                page.wait_for_timeout(12)
            dispatch('mouseReleased', 90, 0)

        def leave_editor():
            if not page.locator('[aria-label="返回笔记库"]').count():
                click('更多工具')
            click('返回笔记库')
            page.get_by_role('button', name='新建笔记', exact=True).wait_for()

        def saved(predicate):
            deadline = time.monotonic() + 15
            while time.monotonic() < deadline:
                records = page.evaluate(READ_DB)
                if predicate(records):
                    return records
                page.wait_for_timeout(100)
            raise AssertionError('Expected persistent state did not arrive')

        try:
            cdp = observe(page)
            page.goto(url, wait_until='networkidle', timeout=45000)
            enable_semantics(page)
            click('新建笔记')
            page.keyboard.press('Control+a')
            page.keyboard.insert_text('旧版升级内容保留')
            click('开始写')
            draw(cdp, 500, 320)
            leave_editor()  # The old app has no save barrier on the update button.
            before = saved(lambda r: len(note(r)[1][0]['objects']) == 1)
            original_note, original_pages = note(before)
            original_ink = original_pages[0]['objects'][0]
            assert original_ink['type'] == 'ink'
            page.evaluate('() => navigator.serviceWorker.ready.then(() => true)')
            page.wait_for_function('navigator.serviceWorker.controller !== null')
            record('old_version_saved_and_offline_controlled', {'pages': len(original_pages), 'ink_samples': len(original_ink['points'])})

            # Publish another build at exactly the same origin. The old worker
            # intentionally keeps its active editors coherent until they close.
            active['root'] = args.web_dir.resolve()
            page.evaluate('async () => (await navigator.serviceWorker.getRegistration()).update().then(() => null)')
            deadline = time.monotonic() + 45
            states = []
            while time.monotonic() < deadline:
                state = page.evaluate("""async () => {
                  const reg = await navigator.serviceWorker.getRegistration();
                  return {waiting: reg?.waiting?.state ?? null,
                          installing: reg?.installing?.state ?? null,
                          active: reg?.active?.state ?? null};
                }""")
                if not states or states[-1] != state:
                    states.append(state)
                if state['waiting'] == 'installed':
                    break
                page.wait_for_timeout(150)
            report['update_states'] = states
            assert state['waiting'] == 'installed', 'New worker never reached the installed waiting state'
            assert note(page.evaluate(READ_DB))[1] == original_pages
            record('new_worker_waits_without_touching_notes', {'waiting': True})
            if args.activation == 'button':
                page.get_by_text('更新已就绪', exact=True).wait_for()
                page.get_by_role('button', name='稍后', exact=True).click()
                page.locator('#note-update').wait_for(state='hidden')
                assert note(page.evaluate(READ_DB))[1] == original_pages
                page.evaluate("window.dispatchEvent(new Event('online'))")
                page.get_by_text('更新已就绪', exact=True).wait_for()
                with page.expect_navigation(wait_until='domcontentloaded', timeout=45000):
                    page.locator('#note-update-apply').click()
                record('owner_can_defer_then_confirm_static_update', {'reloaded': True})
            else:
                page.close()  # No unregister, clear-site-data or IDB writes.
                # Let the last old client retire before opening a new one.
                time.sleep(1)
                page = context.new_page()
                cdp = observe(page)
                page.goto(url, wait_until='networkidle', timeout=45000)
            enable_semantics(page)
            manifest = json.loads((args.web_dir / 'offline-manifest.json').read_text())
            cached_assets = page.evaluate('''async ({version, sha256}) => {
              const expected = 'qingjian-static-' + encodeURIComponent(new URL(location.href).pathname) + '-' + version;
              const names = await caches.keys();
              const cache = await caches.open(expected);
              const failures = [];
              for (const [path, expectedHash] of Object.entries(sha256)) {
                const response = await cache.match(new URL(path, location.href).href);
                if (!response) { failures.push({path, reason: 'missing'}); continue; }
                const actual = Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256', await response.arrayBuffer()))).map(x => x.toString(16).padStart(2, '0')).join('');
                if (actual !== expectedHash) failures.push({path, reason: 'hash mismatch', actual});
              }
              return {names, expected, files_checked: Object.keys(sha256).length, failures};
            }''', {'version': manifest['version'], 'sha256': manifest['sha256']})
            assert cached_assets['names'] == [cached_assets['expected']], cached_assets
            assert not cached_assets['failures'], cached_assets
            record('activated_cache_contains_only_current_build_bytes', cached_assets)
            context.set_offline(True)
            page.reload(wait_until='networkidle')
            enable_semantics(page)
            click('旧版升级内容保留', exact=False)
            page.get_by_role('button', name='书写笔', exact=True).wait_for()
            after_note, after_pages = note(page.evaluate(READ_DB))
            assert after_note['id'] == original_note['id']
            assert after_pages[0] == original_pages[0]
            page.screenshot(path=str(args.output / 'upgraded-editor.jpg'), type='jpeg', quality=86)
            record('new_editor_preserves_old_identifiers_and_raw_ink', {'reopened_offline': True, 'same_notebook_id': True, 'same_page_id': True, 'raw_samples_identical': True})

            draw(cdp, 650, 450)
            leave_editor()
            result = saved(lambda r: len(note(r)[1][0]['objects']) == 2)
            new_pages = note(result)[1]
            assert new_pages[0]['objects'][0] == original_ink
            assert len(new_pages) == 3
            assert sum(p.get('automaticBlank', False) for p in new_pages) == 2
            assert not new_pages[0].get('automaticBlank', False)
            record('post_upgrade_write_adds_tail_without_rewriting_old_ink', {'pages': 3, 'automatic_blank_pages': 2})
            assert not report['page_errors'], report['page_errors']
            report['status'] = 'passed'
        except Exception as error:
            report['status'] = 'failed'
            report['failure'] = str(error)
            try:
                page.screenshot(path=str(args.output / 'failure.jpg'), type='jpeg', quality=86)
                (args.output / 'failure.html').write_text(page.content())
            except Exception:
                pass
            traceback.print_exc()
        finally:
            (args.output / 'upgrade-report.json').write_text(json.dumps(report, ensure_ascii=False, indent=2) + '\n')
            browser.close()
    server.shutdown()
    server.server_close()
    print(json.dumps({'status': report['status'], 'checks': len(report['checks'])}), flush=True)
    return 0 if report['status'] == 'passed' else 1


if __name__ == '__main__':
    raise SystemExit(main())
