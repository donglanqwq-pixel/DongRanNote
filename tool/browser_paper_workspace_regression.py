"""Exercise paper folds and parallel faces through the real Web user interface.

Run via tool/run_project.ps1. Uses only synthetic notes in a retained, dedicated
browser profile; never reads IndexedDB or injects application state.
"""

from __future__ import annotations

import argparse
import functools
import json
import re
import threading
import time
import traceback
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlsplit

from playwright.sync_api import expect, sync_playwright


class QuietHandler(SimpleHTTPRequestHandler):
    def log_message(self, *unused):
        pass


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--web-dir', type=Path, required=True)
    parser.add_argument('--browser', required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--reopen', type=Path,
                        help='Verify the notebook saved by a previous run using its result.json')
    parser.add_argument('--example', type=Path,
                        help='Import the paper-space example and copy an excerpt to a new work note')
    args = parser.parse_args()
    if args.example and args.reopen:
        parser.error('--example and --reopen select different acceptance paths.')
    if args.example and not args.example.is_file():
        parser.error(f'Example missing: {args.example}')
    root = Path(__file__).resolve().parents[1]
    web_dir = args.web_dir.resolve()
    if not (web_dir / 'index.html').is_file():
        parser.error(f'Web build missing: {web_dir / "index.html"}')
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    profile = root / 'build/tool-temp/browser-paper-profile'
    profile.mkdir(parents=True, exist_ok=True)
    run_id = time.strftime('%Y%m%d-%H%M%S') + f'-{time.time_ns() % 1000000:06d}'
    title = f'纸间 Web 验收 {run_id}'
    port = 0
    if args.reopen:
        saved = json.loads(args.reopen.read_text(encoding='utf-8'))
        if Path(saved['profile']) != profile or Path(saved['web_dir']) != web_dir:
            parser.error('Reopen requires the original test profile and Web build.')
        port = urlsplit(saved['url']).port
        title = saved['title']
    report = {
        'status': 'failed', 'web_dir': str(web_dir), 'profile': str(profile),
        'title': title, 'checks': [], 'page_errors': [], 'console_errors': [],
        'coverage_limits': [
            'Headless Chromium mouse input, not physical pen or native platforms.',
            'Ink appearance and clipping require review of the saved JPEGs; no database inspection.',
            'Reload checks saved faces, selected face and fold state. Tracing is a temporary view overlay.',
        ],
    }

    def record(name, **details):
        report['checks'].append({'name': name, **details})

    server = ThreadingHTTPServer(('127.0.0.1', port), functools.partial(
        QuietHandler, directory=str(web_dir)))
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    url = f'http://127.0.0.1:{server.server_port}/?paper-workspace={run_id}'
    report['url'] = url
    try:
        with sync_playwright() as pw:
            context = pw.chromium.launch_persistent_context(
                user_data_dir=str(profile), executable_path=args.browser,
                headless=True, viewport={'width': 1360, 'height': 1000},
                service_workers='block', args=['--enable-unsafe-swiftshader'])
            page = context.new_page()
            page.set_default_timeout(15000)
            page.on('pageerror', lambda error: report['page_errors'].append(str(error)))
            page.on('console', lambda message: report['console_errors'].append(message.text)
                    if message.type == 'error' else None)

            def label(value):
                return page.get_by_role('button', name=value, exact=True).or_(
                    page.get_by_text(value, exact=True)).or_(
                    page.locator(f'[aria-label={json.dumps(value, ensure_ascii=False)}]')
                ).first

            def click(value):
                # Library cards include the page count and date in their accessible name.
                if value == title:
                    card = re.compile(rf'^{re.escape(title)}\s+1\s*页(?:\s|$)')
                    target = page.get_by_role('button', name=card)
                else:
                    target = label(value)
                target.wait_for(state='visible')
                expect(target).to_be_enabled()
                target.scroll_into_view_if_needed()
                # Real pointer clicks exercise Flutter hit testing, not DOM dispatch.
                previous = None
                for _ in range(25):
                    box = target.bounding_box()
                    if box and box == previous:
                        break
                    previous = box
                    page.wait_for_timeout(40)
                assert box, f'No visible bounds: {value}'
                assert 0 <= box['x'] < 1360 and 0 <= box['y'] < 1000, (value, box)
                page.mouse.click(box['x'] + box['width'] / 2,
                                 box['y'] + box['height'] / 2)
                page.wait_for_timeout(400)

            def shot(name):
                page.mouse.move(2, 2)
                page.wait_for_timeout(200)
                page.screenshot(path=str(output / f'{name}.jpg'), type='jpeg', quality=85)
                (output / f'{name}.yml').write_text(
                    page.locator('body').aria_snapshot(), encoding='utf-8')

            def semantics():
                page.wait_for_function(
                    "document.querySelector('flt-semantics-placeholder, flt-semantics-host flt-semantics') !== null")
                placeholder = page.locator('flt-semantics-placeholder')
                if placeholder.count():
                    # Flutter's accessibility opt-in is not application state.
                    placeholder.evaluate('(element) => element.click()')

            def workspace():
                if not label('关闭笔记与页面').is_visible():
                    if not label('笔记与页面').is_visible():
                        click('更多工具')
                    click('笔记与页面')
                label('折叠纸张').wait_for(state='visible')

            def close_workspace():
                if label('关闭笔记与页面').is_visible():
                    click('关闭笔记与页面')

            def faces():
                workspace()
                if not label('新建纸面').is_visible():
                    click('平行纸面')
                label('新建纸面').wait_for(state='visible')

            def drag(points):
                page.mouse.move(*points[0])
                page.mouse.down()
                for point in points[1:]:
                    page.mouse.move(*point, steps=8)
                    page.wait_for_timeout(25)
                page.mouse.up()
                page.wait_for_timeout(500)

            def example():
                report['example'] = str(args.example.resolve())
                click('导入')
                with page.expect_file_chooser() as chooser:
                    click('导入原生笔记')
                chooser.value.set_files(str(args.example.resolve()))
                label('更多工具').wait_for(state='visible')
                label('收起折痕 1').wait_for(state='visible')
                shot('example-01-imported')
                # Real Ctrl+wheel input scales the imported, initially width-fit page.
                page.mouse.move(680, 180)
                page.keyboard.down('Control')
                try:
                    page.mouse.wheel(0, 465)
                    # wheel() enqueues the scroll signal, not the rendered frame.
                    page.wait_for_timeout(180)
                finally:
                    page.keyboard.up('Control')
                page.wait_for_timeout(700)
                shot('example-02-scaled-first-face')
                faces()
                label('拼成正方形').wait_for(state='visible')
                label('首尾配对').wait_for(state='visible')
                expect(label('上一纸面')).to_be_disabled()
                click('首尾配对')
                expect(label('下一纸面')).to_be_disabled()
                close_workspace()
                shot('example-03-second-proof')
                faces()
                click('拼成正方形')
                expect(label('上一纸面')).to_be_disabled()
                close_workspace()
                shot('example-04-first-proof-restored')
                record('example_import_and_switch_both_named_proof_faces')

                # Read the real edge before the modal desk hides canvas semantics.
                edge = page.get_by_role('button', name='收起折痕 1', exact=True).first
                box = edge.bounding_box()
                assert box, 'Source fold edge unavailable; continue from example-04 screenshot'
                full_edge_x = box['x'] + box['width'] / 2
                edge_y = box['y'] + box['height'] / 2
                scale = (full_edge_x - 680 + 18) / 300

                workspace()
                click('摘录台')
                # The real split-note picker supports creating its destination.
                click('新建笔记')
                destination_title = f'纸间工作纸 {run_id}'
                page.get_by_role('textbox').last.fill(destination_title)
                page.get_by_role('textbox').last.press('Enter')
                label('在原稿上框选').wait_for(state='visible')
                expect(label('放到另一侧')).to_be_disabled()
                shot('example-05-new-work-note-and-desk')
                # User zoom is retained on resize; the left pane recentres by -340.
                # Its edge centre is (paperCentre + 300*scale - 18, foldY).
                edge_x = full_edge_x - 340
                left, right = 340 - 275 * scale, 340 + 275 * scale
                top, bottom = edge_y - 100 * scale, edge_y + 505 * scale
                report['example_crop'] = {
                    'scale': scale, 'fold_center': [edge_x, edge_y],
                    'screen_bounds': [left, top, right, bottom],
                }
                assert 0.2 < scale < 1.5 and 0 < left < right < 680 and 60 < top < bottom < 920, (
                    'Crop requires visual continuation from example-05', report['example_crop'])
                drag([(left, top), (right, bottom)])
                label('拖到另一侧').wait_for(state='visible')
                expect(label('放到另一侧')).to_be_enabled()
                shot('example-06-question-and-proof-selected')
                click('放到另一侧')
                label('查看出处').wait_for(state='visible')
                source_link = label('查看出处').bounding_box()
                assert source_link and source_link['x'] >= 680, source_link
                shot('example-07-excerpt-in-work-note')
                record('example_new_work_note_crop_and_quick_place',
                       destination=destination_title, source_link_bounds=source_link)

            try:
                response = page.goto(url, wait_until='networkidle', timeout=60000)
                assert response and response.ok, 'Web build did not load'
                provenance = context.request.get(
                    f'http://127.0.0.1:{server.server_port}/build-provenance.json')
                assert provenance.ok, 'Build provenance missing'
                report['build'] = provenance.json()
                semantics()
                if args.example:
                    example()
                elif not args.reopen:
                    click('新建笔记')
                    page.get_by_role('textbox').last.fill(title)
                    page.get_by_role('textbox').last.press('Enter')
                    label('更多工具').wait_for(state='visible')
                    workspace()
                    click('适合页面')
                    close_workspace()
                    # Fit the synthetic blank page first, then draw away from chrome.
                    # The centre lane remains inside the fitted paper at this viewport.
                    drag([(620, 270), (655, 285), (690, 270), (725, 285)])
                    expect(label('撤销')).to_be_enabled()
                    shot('01-original-ink')
                    record('created_synthetic_note_and_drew_with_mouse')

                    workspace()
                    shot('02-paper-workspace')
                    click('折叠纸张')
                    close_workspace()
                    label('取消折叠纸张').wait_for(state='visible')
                    drag([(650, 390), (650, 430), (650, 475), (650, 520)])
                    expect(label('取消折叠纸张')).not_to_be_visible()
                    label('收起折痕 1').wait_for(state='visible')
                    shot('03-fold-open')
                    drag([(620, 435), (650, 455), (685, 435), (715, 455)])
                    shot('04-fold-written')
                    # Reach the lower edge, then write in the newly opened
                    # space. All three marks must fold away and return.
                    drag([(535, 488), (566, 510), (595, 485)])
                    drag([(713, 586), (747, 602), (785, 560)])
                    shot('04b-fold-extended')
                    click('收起折痕 1')
                    label('展开折痕 1').wait_for(state='visible')
                    shot('05-fold-collapsed')
                    click('展开折痕 1')
                    label('收起折痕 1').wait_for(state='visible')
                    shot('06-fold-expanded')
                    record('pull_fold_write_collapse_and_expand', pull_screen_y=[390, 520],
                           extension_strokes=2)

                    faces()
                    click('新建纸面')
                    label('纸面 1').wait_for(state='visible')
                    label('纸面 2').wait_for(state='visible')
                    expect(label('下一纸面')).to_be_disabled()
                    expect(label('上一纸面')).to_be_enabled()
                    shot('07-second-face-created')
                    close_workspace()
                    drag([(620, 310), (650, 330), (680, 310), (710, 330)])
                    shot('08-second-face-ink')
                    faces()
                    click('透写 纸面 1')
                    label('关闭透写 纸面 1').wait_for(state='visible')
                    close_workspace()
                    shot('09-tracing')
                    faces()
                    click('纸面 1')
                    expect(label('上一纸面')).to_be_disabled()
                    expect(label('下一纸面')).to_be_enabled()
                    close_workspace()
                    label('收起折痕 1').wait_for(state='visible')
                    shot('10-original-face-restored')
                    record('new_parallel_face_write_trace_and_switch_back')

                    # Leave via the product save barrier before reloading the same origin.
                    if not label('返回笔记库').is_visible():
                        click('更多工具')
                    click('返回笔记库')
                    label('新建笔记').wait_for(state='visible')
                if not args.example:
                    page.reload(wait_until='networkidle', timeout=60000)
                    semantics()
                    click(title)
                    label('更多工具').wait_for(state='visible')
                    label('收起折痕 1').wait_for(state='visible')
                    shot('11-reopened-fold')
                    faces()
                    label('纸面 1').wait_for(state='visible')
                    label('纸面 2').wait_for(state='visible')
                    expect(label('上一纸面')).to_be_disabled()
                    expect(label('下一纸面')).to_be_enabled()
                    click('纸面 2')
                    expect(label('下一纸面')).to_be_disabled()
                    expect(label('上一纸面')).to_be_enabled()
                    close_workspace()
                    shot('12-reopened-second-face')
                    record('reload_user_reopen_preserves_two_faces_active_face_and_expanded_fold')
                assert not report['page_errors'], report['page_errors']
                assert not report['console_errors'], report['console_errors']
                report['status'] = 'passed'
            except Exception as error:
                report['failure'] = str(error)
                report['traceback'] = traceback.format_exc()
                try:
                    shot('failure')
                except Exception as capture_error:
                    report['capture_error'] = str(capture_error)
            finally:
                context.close()
    except Exception as error:
        report['status'] = 'failed'
        report['failure'] = str(error)
        report['traceback'] = traceback.format_exc()
    finally:
        server.shutdown()
        server.server_close()
        thread.join(timeout=5)
        (output / 'result.json').write_text(
            json.dumps(report, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
        summary = f"{report['status']}: {len(report['checks'])} checks\n"
        if report.get('failure'):
            summary += report['failure'] + '\n'
        (output / 'summary.txt').write_text(summary, encoding='utf-8')
        print(summary, end='', flush=True)
    return 0 if report['status'] == 'passed' else 1


if __name__ == '__main__':
    raise SystemExit(main())
