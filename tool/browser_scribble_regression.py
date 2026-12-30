"""Replay pen write / scribble / undo / redo on a served Web build in isolated Edge."""
import argparse
import json
import math
import re
import threading
import time
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urljoin

from playwright.sync_api import expect, sync_playwright
from browser_records import READ_DB


def main():
    p = argparse.ArgumentParser(description=__doc__)
    target = p.add_mutually_exclusive_group(required=True)
    target.add_argument('--web-dir', type=Path)
    target.add_argument('--url')
    p.add_argument('--browser', required=True)
    p.add_argument('--output', type=Path, required=True)
    p.add_argument('--port', type=int, default=48137, help='Isolated loopback test port')
    p.add_argument('--start-path', default='/', help='Path below the loopback web directory')
    micro_mode = p.add_mutually_exclusive_group()
    micro_mode.add_argument('--micro', action='store_true', help='Expect micro erase to execute')
    micro_mode.add_argument('--micro-retained', action='store_true', help='Expect the old build to retain this gesture')
    p.add_argument('--sweep', choices=('parallel', 'cross'), default='parallel',
                   help='Original parallel passes or a tight perpendicular sweep for unified intent')
    p.add_argument('--partial', action='store_true', help='Exercise a curved clipping remainder')
    p.add_argument('--dense', action='store_true', help='Exercise intersecting contours in dense ink')
    p.add_argument('--detached-dot', action='store_true', help='Complete a detached dot over the swept stem')
    p.add_argument('--large-block', action='store_true', help='Exercise whole-block deletion and exterior retention')
    p.add_argument('--matrix', action='store_true', help='Exercise a compact matrix equation written with the pen')
    p.add_argument('--reopen', action='store_true',
                   help='Also split a line with the eraser, reload and continue writing')
    p.add_argument('--ink-version', type=int, default=10, help='Expected version of newly written ink')
    args = p.parse_args()
    args.output.mkdir(parents=True, exist_ok=False)
    server = None
    url = args.url
    if not url:
        class QuietHandler(SimpleHTTPRequestHandler):
            def log_message(self, *_):
                pass
        server = ThreadingHTTPServer(
            ('127.0.0.1', args.port), partial(QuietHandler, directory=args.web_dir.resolve()))
        threading.Thread(target=server.serve_forever, daemon=True).start()
        url = f'http://127.0.0.1:{server.server_port}/{args.start_path.strip("/")}'
        if not url.endswith('/'):
            url += '/'
    errors = []
    evidence = dict(url=url, page_errors=errors)
    report_path = args.output/'result.json'

    def save_report():
        report_path.write_text(json.dumps(evidence, ensure_ascii=False, indent=2), encoding='utf8')
    try:
        with sync_playwright() as pw:
            browser = pw.chromium.launch(executable_path=args.browser, headless=True,
                args=['--enable-unsafe-swiftshader'])
            context = browser.new_context(viewport={'width': 1180, 'height': 820})
            page = context.new_page()
            page.on('pageerror', lambda e: errors.append(str(e)))
            page.set_default_timeout(15000)
            response = page.goto(url, wait_until='networkidle', timeout=45000)
            assert response.ok, response.status
            provenance = context.request.get(urljoin(page.url, 'build-provenance.json'))
            assert provenance.ok, provenance.status
            evidence['build'] = provenance.json()
            def library_ready():
                page.wait_for_function(
                    "document.querySelector('flt-semantics-placeholder, flt-semantics-host flt-semantics') != null")
                placeholder = page.locator('flt-semantics-placeholder')
                if placeholder.count():
                    placeholder.evaluate('(e) => e.click()')
                page.get_by_role('button', name='新建笔记', exact=True).wait_for()

            def editor_ready():
                page.get_by_role('button', name='书写笔', exact=True).wait_for()
                page.add_style_tag(content='flt-semantics-host, flt-semantics-host * { pointer-events:none!important; }')
                page.wait_for_timeout(800)

            def check_book(stage):
                data = page.evaluate(READ_DB)
                ids = data['catalog']['notebooks']
                assert len(ids) == 1, (stage, ids)
                saved = data['notebook/' + ids[0]]
                evidence[stage] = {'id': ids[0], 'title': saved['title']}
                assert saved['title'] == title, (stage, saved['title'])
                return ids[0]

            def capture_failure(stage):
                page.screenshot(path=args.output/(stage + '.jpg'), type='jpeg', quality=85)
                evidence[stage + '_view'] = page.locator('body').aria_snapshot()

            library_ready()

            def use(label):
                node = page.get_by_role('button', name=label, exact=True).or_(
                    page.get_by_text(label, exact=True)).first
                node.wait_for()
                box = node.bounding_box()
                page.mouse.click(box['x'] + box['width']/2, box['y'] + box['height']/2)
                page.wait_for_timeout(350)

            def draw(points, subdivisions, delay):
                def emit(event, x, y):
                    session.send('Input.dispatchMouseEvent', dict(
                        type=event, x=x, y=y, pointerType='pen', button='left',
                        buttons=int(event != 'mouseReleased'), force=.5,
                    ))
                emit('mousePressed', *points[0])
                for (ax, ay), (bx, by) in zip(points, points[1:]):
                    for i in range(1, subdivisions+1):
                        t = i/subdivisions
                        emit('mouseMoved', ax+(bx-ax)*t, ay+(by-ay)*t)
                        page.wait_for_timeout(delay)
                emit('mouseReleased', *points[-1])

            def observe(label, predicate):
                # Use the app's real save barrier; autosave intentionally
                # checkpoints at 64 edits or two minutes, not after each pen up.
                assert page.evaluate('() => window.qingjianFlushBeforeClose()') is True
                deadline = time.monotonic() + 8
                objects = []
                while time.monotonic() < deadline:
                    data = page.evaluate(READ_DB)
                    ids = data.get('catalog', {}).get('notebooks', [])
                    if ids:
                        note = data[f'notebook/{ids[0]}']
                        objects = data[f'page/{ids[0]}/{note["pageIds"][0]}']['objects']
                        if predicate(objects):
                            return objects
                    page.wait_for_timeout(100)
                raise AssertionError(f'{label}: persistence has {len(objects)} objects')

            use('新建笔记')
            title = '划删回归'
            try:
                name = page.get_by_role('textbox')
                # Flutter initializes the accessible input on focus, not mount.
                name.focus()
                expect(name).to_have_value(re.compile(r'\S+'))
                name.fill(title)
                expect(name).to_have_value(title)
                name.press('Enter')
                editor_ready()
                book_id = check_book('created')
            except Exception:
                capture_failure('opening')
                raise
            session = context.new_cdp_session(page)
            # Complete initial viewport handoff before measuring screen-space
            # positions: the first ink commit can still shift the blank page.
            draw([(560,576),(620,576)], 12, 12)
            observe('warmup stroke has rendered and saved', lambda o: len(o)==1)
            use('撤销')
            observe('warmup was fully undone', lambda o: not o)
            for y in (425, 438, 452, 525):
                draw([(548,y),(630,y)], 15, 12)
                page.wait_for_timeout(160)
            page.screenshot(path=args.output/'before.jpg', type='jpeg', quality=80)
            before = observe('four original strokes', lambda o: len(o)==4)
            assert all(o['type']=='ink' and o['inkVersion']==args.ink_version for o in before)

            def sweep(dy=0):
                if args.sweep == 'cross':
                    points = [(525 + i * 130 / 14, 391 if i % 2 == 0 else 477)
                              for i in range(15)]
                    subdivisions = 4
                else:
                    points = [(510,391),(680,403),(510,418),(680,433),
                              (510,449),(680,464),(510,477)]
                    subdivisions = 12
                draw([(x, y+dy) for x, y in points], subdivisions, 9)

            evidence['sweep'] = args.sweep
            sweep()
            neighbor = before[-1]
            try:
                observe('exactly the neighbor survives', lambda o: o == [neighbor])
            finally:
                page.wait_for_timeout(450)
                page.screenshot(path=args.output/'after.jpg', type='jpeg', quality=80)
            use('撤销')
            observe('undo restores original IDs and geometry', lambda o: o == before)
            use('重做')
            observe('redo preserves the original neighbor', lambda o: o == [neighbor])
            if args.matrix:
                def matrix_points(points):
                    return [(530 + x, 169 + y) for x, y in points]

                equation = [
                    [(13, 59), (32, 33), (33, 57), (48, 35), (54, 61)],
                    [(72, 46), (85, 46)], [(72, 57), (86, 57)],
                    [(120, 24), (105, 24), (105, 49), (105, 78), (105, 104), (120, 104)],
                    [(229, 20), (245, 20), (245, 45), (245, 73), (245, 101), (229, 101)],
                    *[[(x, y + 8), (x + 13, y), (x + 24, y + 12), (x + 10, y + 24)]
                      for y in (36, 66) for x in (133, 179)],
                ]
                for stroke in equation:
                    draw(matrix_points(stroke), 6, 12)
                written = observe('nine equation strokes are stored beside existing ink',
                                  lambda o: len(o) == len(equation) + 1 and o[0] == neighbor)
                page.screenshot(path=args.output/'matrix-before.jpg', type='jpeg', quality=85)
                matrix_sweep = [(48, 26), (253, 42), (255, 45), (30, 44), (27, 48), (256, 62),
                         (254, 67), (23, 57), (24, 62), (256, 79), (255, 85), (25, 73),
                         (27, 78), (251, 97), (250, 103), (30, 90)]
                draw(matrix_points(matrix_sweep), 8, 7)
                try:
                    observe('one compact sweep removes the equation and keeps existing ink',
                            lambda o: o == [neighbor])
                finally:
                    page.wait_for_timeout(450)
                    page.screenshot(path=args.output/'matrix-after.jpg', type='jpeg', quality=85)
                use('撤销')
                observe('undo restores the exact equation', lambda o: o == written)
                use('重做')
                observe('redo preserves exact outside ink', lambda o: o == [neighbor])
                evidence['matrix_equation_undo_redo_exact'] = True
            if args.micro or args.micro_retained:
                # Measure CSS-to-page scale from the still-visible 82 px line.
                xs = [point[0] for point in neighbor['points']]
                factor = (max(xs) - min(xs)) / 82
                assert .2 < factor < 3, factor
                half = .50 / factor
                x, y = 584, 350
                draw([(x+3*half, y+8*half), (x+13*half, y+8*half)], 4, 18)
                two = observe('micro target lands next to retained ink', lambda o: len(o)==2)
                assert two[0] == neighbor
                steps = [0, .3, 2, 2.3, 5, 5.2, 5.6, 7.5, 8, 8.2, 11, 12,
                         12.2, 13, 13.2, 15.8, 16]
                micro = [(x+step*half, y+(16 if i%2 else 0)*half)
                         for i, step in enumerate(steps)]
                extent = math.dist(micro[0], (x+16*half, y+16*half)) * factor
                evidence['micro_nominal_page_diameter'] = extent
                crop = dict(x=x-25, y=y-25, width=70, height=70)
                page.screenshot(path=args.output/'micro-before.jpg', type='jpeg', quality=90, clip=crop)
                draw(micro, 1, 22)
                try:
                    if args.micro_retained:
                        observe('old build retains target and gesture', lambda o: len(o)==3 and o[:2]==two)
                        evidence['micro_retained'] = True
                    else:
                        observe('micro gesture erases only its target', lambda o: o == [neighbor])
                        use('撤销')
                        observe('one undo restores the micro target', lambda o: o == two)
                        use('重做')
                        observe('one redo preserves the original neighbor', lambda o: o == [neighbor])
                        evidence['micro_undo_redo_exact'] = True
                finally:
                    page.wait_for_timeout(450)
                    page.screenshot(path=args.output/'micro-after.jpg', type='jpeg', quality=90, clip=crop)
            if args.partial:
                curve = [(557,338),(590,348),(621,326),(652,346),
                         (680,332),(720,360),(759,340),(801,351)]
                draw(curve, 5, 12)
                with_curve = observe('curved ink was stored', lambda o: len(o)==2 and o[0]==neighbor)
                stroke = with_curve[-1]
                assert stroke['smoothing'] > 0, stroke['smoothing']
                page.screenshot(path=args.output/'partial-before.jpg', type='jpeg', quality=80)
                sweep(-95)
                try:
                    retained = observe('curved stroke is clipped without re-smoothing',
                        lambda o: len(o)==2 and o[0]==neighbor and o[1]['id']==stroke['id']
                        and o[1]['smoothing']==0 and o[1]['points']!=stroke['points'])
                    assert retained[1]['width'] < stroke['width']*.75
                finally:
                    page.wait_for_timeout(450)
                    page.screenshot(path=args.output/'partial-after.jpg', type='jpeg', quality=80)
                use('撤销')
                observe('undo restores curved stroke', lambda o: o == with_curve)
                use('重做')
                observe('redo restores exact clipped geometry', lambda o: o == retained)
                evidence['partial_undo_redo_exact'] = True
            if args.dense:
                # Overlapping wavy strokes exercise contour checks. Only the
                # internal group is swept; keep the real outside ink as is.
                kept_count = 2 if args.partial else 1
                kept = observe('outside ink is present', lambda o: len(o)==kept_count)
                for i in range(18):
                    y = 409 + 2.6*i
                    wave = [(548+11.7*j, y+(2.0 if j%2 else -2.0)) for j in range(8)]
                    draw(wave, 2, 8)
                dense = observe('all dense test strokes are stored',
                    lambda o: len(o)==kept_count+18 and o[:kept_count]==kept)
                page.screenshot(path=args.output/'dense-before.jpg', type='jpeg', quality=80)
                for i in range(2):
                    sweep()
                    try:
                        observe('one sweep deletes dense group only', lambda o: o==kept)
                    finally:
                        page.wait_for_timeout(450)
                        page.screenshot(path=args.output/f'dense-after-{i+1}.jpg', type='jpeg', quality=80)
                    use('撤销')
                    observe('one undo restores the full dense group', lambda o: o==dense)
                use('重做')
                observe('one redo restores the exact outside ink', lambda o: o==kept)
                evidence['dense_undo_redo_exact'] = True
                evidence['dense_deleted_count'] = 18
            if args.detached_dot:
                kept_count = 2 if args.partial else 1
                kept = observe('outside ink is present before the dot case',
                               lambda o: len(o)==kept_count)
                draw([(610,604),(613,634)], 10, 12)
                draw([(609,583),(611,588)], 5, 12)
                draw([(650,583),(652,588)], 5, 12)
                dotted = observe('stem, dot and neighboring dot are stored',
                                 lambda o: len(o)==kept_count+3 and o[:kept_count]==kept)
                page.screenshot(path=args.output/'dot-before.jpg', type='jpeg', quality=85)
                preserved = kept + [dotted[-1]]
                draw([(540,595),(665,603),(540,611),(665,620),(540,628),
                      (665,636),(540,644)], 10, 8)
                try:
                    observe('detached dot follows stem, neighboring dot survives',
                            lambda o: o==preserved)
                finally:
                    page.wait_for_timeout(450)
                    page.screenshot(path=args.output/'dot-after.jpg', type='jpeg', quality=85)
                use('撤销')
                observe('undo restores exact stem and dot', lambda o: o==dotted)
                use('重做')
                observe('redo restores exact neighboring ink', lambda o: o==preserved)
                evidence['detached_dot_undo_redo_exact'] = True
            if args.large_block:
                outside_count = (2 if args.partial else 1) + int(args.detached_dot)
                kept = observe('outside ink is present before the block case',
                               lambda objects: len(objects) == outside_count)
                draw([(430, 92), (430, 152)], 10, 12)
                draw([(430, 154), (444, 180)], 8, 12)
                for y in (163, 205, 246):
                    for x in (490, 548, 610):
                        draw([(x, y), (x + 9, y + 20)], 6, 12)
                with_block = observe(
                    'the three rows and exterior pen stroke are stored',
                    lambda objects: len(objects) == outside_count + 11
                    and objects[:outside_count] == kept)
                page.screenshot(path=args.output/'large-block-before.jpg', type='jpeg', quality=85)
                preserved = kept + [with_block[outside_count]]
                trace = [(396, 142), (666, 145), (672, 151), (394, 168),
                         (394, 173), (667, 192), (673, 204), (394, 230),
                         (394, 238), (670, 258), (668, 276), (395, 280)]
                draw(trace, 8, 6)
                try:
                    observe('broad sweep deletes ten targets and keeps exterior ink exactly',
                            lambda objects: objects == preserved)
                finally:
                    page.wait_for_timeout(450)
                    page.screenshot(path=args.output/'large-block-after.jpg', type='jpeg', quality=85)
                use('撤销')
                observe('undo restores all eleven strokes', lambda objects: objects == with_block)
                use('重做')
                observe('redo restores exact exterior ink', lambda objects: objects == preserved)
                evidence['large_block_undo_redo_exact'] = True
            if args.reopen:
                # A different tool now cuts one new stroke on the same page.
                prior = observe('existing ink', lambda o: o and o[0] == neighbor)
                draw([(475, 655), (734, 655)], 24, 10)
                written = observe('new line', lambda o: o[:-1] == prior)
                use('橡皮擦')
                draw([(600, 627), (600, 683)], 12, 12)
                split = observe('two separate fragments and unchanged neighbors',
                                lambda o: o[:-2] == prior and o[-2]['id'] == written[-1]['id']
                                and o[-1]['id'] not in {item['id'] for item in written})
                assert all(0 < part['width'] < written[-1]['width'] for part in split[-2:])
                assert split[-2]['position'][0] + split[-2]['width'] < split[-1]['position'][0]
                use('撤销')
                observe('one undo restores unsplit line', lambda o: o == written)
                use('重做')
                observe('one redo restores both fragments', lambda o: o == split)
                evidence['eraser_split_undo_redo_exact'] = True
                use('书写笔')
                use('更多工具')
                use('返回笔记库')
                page.get_by_role('button', name='新建笔记', exact=True).wait_for()
                page.reload(wait_until='networkidle')
                try:
                    library_ready()
                    assert check_book('reloaded') == book_id
                    book = page.get_by_role('button', name=re.compile('^'+title)).or_(
                        page.get_by_role('group', name=re.compile('^'+title))).first
                    book.wait_for()
                    page.wait_for_timeout(500)
                    box = book.bounding_box()
                    page.mouse.click(box['x']+box['width']/2, box['y']+box['height']/2)
                    editor_ready()
                except Exception:
                    capture_failure('reopen')
                    raise
                observe('reopen exact retained ink', lambda o: o == split)
                page.screenshot(path=args.output/'reopened.jpg', type='jpeg', quality=85)
                draw([(530, 550), (570, 590), (690, 557)], 12, 10)
                observe('continue writing after reopening', lambda o: o[:-1] == split)
                page.screenshot(path=args.output/'continued.jpg', type='jpeg', quality=85)
                evidence['reopened_and_continued_exact'] = True
            assert not errors, errors
            evidence.update(browser=browser.version, ink_version=args.ink_version, before_count=4, after_count=1,
                            undo_exact=True, redo_exact=True, passed=True)
            save_report()
            context.close()
            browser.close()
    except Exception as error:
        evidence['failure'] = str(error)
        raise
    finally:
        if not report_path.exists():
            save_report()
        if server:
            server.shutdown()
            server.server_close()


if __name__ == '__main__':
    main()
