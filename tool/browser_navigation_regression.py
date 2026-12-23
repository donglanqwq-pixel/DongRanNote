#!/usr/bin/env python3
"""Exercise real browser touch navigation and position-driven toolbar layout."""
from __future__ import annotations

import argparse
import functools
import json
import math
import re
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
    parser.add_argument('--web-dir', type=Path, default=Path('build/web'))
    parser.add_argument('--output', type=Path, default=Path('artifacts/reports/verification/0.3.1/browser-navigation'))
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)

    class Handler(SimpleHTTPRequestHandler):
        def log_message(self, *unused):
            pass

    server = ThreadingHTTPServer(('127.0.0.1', 0), functools.partial(Handler, directory=str(args.web_dir.resolve())))
    threading.Thread(target=server.serve_forever, daemon=True).start()
    url = f'http://127.0.0.1:{server.server_port}/'
    report = {
        'provenance': json.loads((args.web_dir / 'build-provenance.json').read_text()),
        'scope': 'Real Chromium touch events and mouse gestures; isolated test storage; not physical Pencil hardware',
        'coverage_limits': [
            'Navigation outcome checks verify the upright rotation threshold and pinch. '
            'Pan translation and intermediate animation frames are covered by Flutter widget regressions.',
        ],
        'checks': [], 'page_errors': [],
    }

    def record(name, details):
        report['checks'].append({'name': name, 'passed': True, 'details': details})
        print(name, json.dumps(details, ensure_ascii=False), flush=True)

    with sync_playwright() as pw:
        browser = pw.chromium.launch(executable_path=args.browser, headless=True,
            args=['--disable-dev-shm-usage', '--no-sandbox', '--enable-unsafe-swiftshader'])
        context = browser.new_context(viewport={'width': 1280, 'height': 900}, has_touch=True)
        page = context.new_page()
        page.set_default_timeout(15000)
        page.on('pageerror', lambda error: report['page_errors'].append(str(error)))
        report['browser'] = browser.version
        cdp = context.new_cdp_session(page)

        def control(name):
            quoted = json.dumps(name, ensure_ascii=False)
            return page.get_by_role('button', name=name, exact=True).or_(
                page.locator(f'[role="group"][aria-label^={quoted}]')).or_(
                page.get_by_text(name, exact=True)).first

        def click(name):
            item = control(name)
            item.wait_for(state='visible')
            assert item.is_enabled(), name
            previous = None
            for _ in range(25):
                box = item.bounding_box()
                if box and box == previous:
                    break
                previous = box
                page.wait_for_timeout(40)
            assert box, name
            page.mouse.click(box['x'] + box['width'] / 2, box['y'] + box['height'] / 2)

        def prepare():
            page.goto(url, wait_until='networkidle', timeout=45000)
            page.locator('flt-semantics-placeholder').evaluate('(e) => e.click()')
            control('新建笔记').wait_for()

        def read_view():
            click('更多工具')
            control('插入内容').wait_for()
            pattern = r'^(\d+)%\s*·\s*(-?\d+(?:\.\d+)?)°$'
            deadline = time.monotonic() + 8
            match = None
            while time.monotonic() < deadline:
                labels = page.locator('[aria-label]').evaluate_all(
                    '(nodes) => nodes.map(n => n.getAttribute("aria-label"))')
                labels.extend(page.locator('body').inner_text().splitlines())
                match = next((m for value in labels if (m := re.match(pattern, value or ''))), None)
                if match:
                    break
                page.wait_for_timeout(80)
            assert match, {'reason': 'Visible view status missing', 'labels': labels}
            result = {'scale_percent': int(match.group(1)), 'rotation_degrees': float(match.group(2))}
            # Dismiss the observed bottom sheet through its outside barrier.
            page.mouse.click(30, 100)
            control('更多工具').wait_for()
            page.wait_for_timeout(300)
            return result

        def touch(degrees, dx=0, dy=0, factor=1):
            def points(fraction):
                angle = math.radians(degrees * fraction)
                radius = 110 * (1 + (factor - 1) * fraction)
                cx, cy = 650 + dx * fraction, 440 + dy * fraction
                return [{'id': i + 1, 'x': cx + sign * radius * math.cos(angle),
                         'y': cy + sign * radius * math.sin(angle),
                         'radiusX': 2, 'radiusY': 2, 'force': 1}
                        for i, sign in enumerate([-1, 1])]
            cdp.send('Input.dispatchTouchEvent', {'type': 'touchStart', 'touchPoints': points(0)})
            for step in range(1, 13):
                cdp.send('Input.dispatchTouchEvent', {'type': 'touchMove', 'touchPoints': points(step / 12)})
                page.wait_for_timeout(18)
            cdp.send('Input.dispatchTouchEvent', {'type': 'touchEnd', 'touchPoints': []})
            page.wait_for_timeout(250)

        def saved_settings(dock):
            deadline = time.monotonic() + 10
            while time.monotonic() < deadline:
                records = page.evaluate(READ_DB)
                settings = records['catalog'].get('settings', {})
                if settings.get('toolbarDock') == dock:
                    return settings
                page.wait_for_timeout(80)
            raise AssertionError(f'Toolbar did not persist dock={dock}: {settings}')

        initial_page_keys = None

        def assert_blank_pages():
            records = page.evaluate(READ_DB)
            pages = {key: value for key, value in records.items() if key.startswith('page/')}
            assert pages, {'reason': 'No saved pages: an empty result cannot prove navigation preserved ink'}
            if initial_page_keys is not None:
                assert set(pages) == initial_page_keys, {
                    'reason': 'Navigation or toolbar interaction changed saved page identities',
                    'before': sorted(initial_page_keys), 'after': sorted(pages),
                }
            assert all(isinstance(value['objects'], list) for value in pages.values()), {
                'reason': 'Unexpected saved objects format', 'pages': sorted(pages),
            }
            counts = {key: len(value['objects']) for key, value in pages.items()}
            assert all(count == 0 for count in counts.values()), {
                'reason': 'Navigation or toolbar interaction left ink on the canvas', 'object_counts': counts,
            }
            return {'pages': len(pages), 'object_count': 0, 'page_keys': sorted(pages)}

        def toolbar_handle_box():
            handle = page.locator('[aria-description="拖动到画布任意位置"]')
            handle.wait_for(state='visible')
            assert handle.count() == 1, 'Drag handle must have one semantic target'
            previous = None
            stable = False
            box = None
            for _ in range(25):
                box = handle.bounding_box()
                if box and box == previous:
                    stable = True
                    break
                previous = box
                page.wait_for_timeout(40)
            assert stable and box, {'reason': 'Drag handle did not reach stable visible bounds', 'box': box}
            assert all(math.isfinite(box[key]) for key in ['x', 'y', 'width', 'height']), box
            assert any(abs(box['width'] - width) <= 1 and abs(box['height'] - height) <= 1
                       for width, height in [(24, 40), (40, 24)]), {
                'reason': 'Drag handle semantics must bound the visible grip, not the viewport', 'box': box,
            }
            viewport = page.viewport_size
            assert viewport and box['x'] >= 0 and box['y'] >= 0, box
            assert box['x'] + box['width'] <= viewport['width'], box
            assert box['y'] + box['height'] <= viewport['height'], box
            return box

        def toolbar_bounds(vertical):
            names = ['返回笔记库', '撤销', '重做', 'Pencil / 鼠标：书写笔',
                     'Pencil / 鼠标：橡皮擦', 'Pencil / 鼠标：圈选', '笔刷设置', '更多工具']
            boxes = [control(name).bounding_box() for name in names]
            assert all(boxes)
            for name, box in zip(names, boxes):
                assert box['x'] >= 0 and box['y'] >= 0, (name, box)
                assert box['x'] + box['width'] <= 1280 and box['y'] + box['height'] <= 900, (name, box)
            first, last = boxes[0], boxes[-1]
            horizontal_distance = abs(last['x'] - first['x'])
            vertical_distance = abs(last['y'] - first['y'])
            assert (vertical_distance > horizontal_distance) == vertical, boxes
            return {'vertical': vertical, 'buttons_inside_viewport': len(boxes)}

        def drag_toolbar(x, y, dock):
            box = toolbar_handle_box()
            page.mouse.move(box['x'] + box['width'] / 2, box['y'] + box['height'] / 2)
            page.mouse.down()
            page.mouse.move(x, y, steps=35)
            page.mouse.up()
            settings = saved_settings(dock)
            page.wait_for_timeout(350)
            details = toolbar_bounds(dock in ['left', 'right'])
            details['settings'] = {key: settings[key] for key in ['toolbarX', 'toolbarY', 'toolbarDock']}
            details['handle_before'] = box
            details['handle_after'] = toolbar_handle_box()
            details['blank_pages'] = assert_blank_pages()
            return details

        try:
            prepare()
            click('新建笔记')
            page.get_by_role('textbox').fill('导航与工具栏回归')
            page.get_by_role('textbox').press('Enter')
            control('更多工具').wait_for()
            before = read_view()
            initial_page_keys = set(assert_blank_pages()['page_keys'])
            assert before['rotation_degrees'] == 0
            touch(12, dx=75, dy=35, factor=1.12)
            after = read_view()
            report['subthreshold_observation'] = {'before': before, 'after': after}
            assert abs(after['rotation_degrees']) <= .1, after
            assert after['scale_percent'] >= before['scale_percent'] + 5, (before, after)
            record('twelve_degree_drag_noise_keeps_upright_and_allows_pinch', {'before': before, 'after': after})

            touch(40)
            rotated = read_view()
            assert 15 < rotated['rotation_degrees'] <= 45, rotated
            record('intentional_rotation_after_threshold', rotated)
            record('touch_navigation_never_commits_ink', assert_blank_pages())

            for x, y, dock in [(30, 450, 'left'), (1245, 450, 'right'), (650, 24, 'top')]:
                record('toolbar_auto_orientation_' + dock, drag_toolbar(x, y, dock))
            final = drag_toolbar(30, 450, 'left')
            page.screenshot(path=str(args.output / 'vertical-toolbar.png'))
            prepare()
            click('导航与工具栏回归')
            control('更多工具').wait_for()
            page.wait_for_timeout(350)
            settings = saved_settings('left')
            assert {k: settings[k] for k in final['settings']} == final['settings']
            toolbar_bounds(True)
            reloaded_handle = toolbar_handle_box()
            assert all(abs(reloaded_handle[key] - final['handle_after'][key]) <= 1
                       for key in ['x', 'y', 'width', 'height']), {
                'reason': 'Reloaded toolbar did not restore its actual visible position',
                'before': final['handle_after'], 'after': reloaded_handle,
            }
            record('toolbar_orientation_and_position_survive_reload', {
                'settings': final['settings'], 'handle_before_reload': final['handle_after'],
                'handle_after_reload': reloaded_handle, 'blank_pages': assert_blank_pages(),
            })
            assert not report['page_errors'], report['page_errors']
            report['status'] = 'passed'
        except Exception as error:
            report['status'] = 'failed'
            report['failure'] = str(error)
            try:
                page.screenshot(path=str(args.output / 'failure.png'))
                (args.output / 'failure.html').write_text(page.content())
            except Exception:
                pass
            traceback.print_exc()
        finally:
            (args.output / 'navigation-report.json').write_text(json.dumps(report, ensure_ascii=False, indent=2) + '\n')
            browser.close()
    server.shutdown()
    server.server_close()
    print(json.dumps({'status': report['status'], 'checks': len(report['checks'])}), flush=True)
    return 0 if report['status'] == 'passed' else 1


if __name__ == '__main__':
    raise SystemExit(main())
