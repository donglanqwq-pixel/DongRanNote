"""Exercise the real export preview with an isolated browser and fixture note."""

from __future__ import annotations

import argparse
import functools
import json
import threading
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

from playwright.sync_api import expect, sync_playwright


class QuietHandler(SimpleHTTPRequestHandler):
    def log_message(self, *unused):
        pass


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--browser', required=True)
    parser.add_argument('--web-dir', type=Path, required=True)
    parser.add_argument('--fixture', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    report = {'checks': [], 'errors': [], 'passed': False}
    with ThreadingHTTPServer(('127.0.0.1', 0), functools.partial(
        QuietHandler, directory=str(args.web_dir.resolve()),
    )) as server:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            with sync_playwright() as pw:
                browser = pw.chromium.launch(executable_path=args.browser, headless=True)
                context = browser.new_context(viewport={'width': 1180, 'height': 900}, service_workers='block')
                page = context.new_page()
                page.set_default_timeout(20000)
                page.on('pageerror', lambda error: report['errors'].append(str(error)))

                def label(value):
                    return page.get_by_role('button', name=value, exact=True).or_(
                        page.get_by_text(value, exact=True)).or_(
                        page.locator(f'[aria-label={json.dumps(value, ensure_ascii=False)}]')
                    ).first

                def click(value):
                    element = label(value)
                    element.wait_for()
                    expect(element).to_be_enabled()
                    box = element.bounding_box()
                    assert box, value
                    page.mouse.click(box['x'] + box['width'] / 2, box['y'] + box['height'] / 2)
                    page.wait_for_timeout(400)

                def shot(name):
                    page.screenshot(path=str(args.output / f'{name}.png'))
                    (args.output / f'{name}.yml').write_text(page.locator('body').aria_snapshot(), encoding='utf-8')

                try:
                    page.goto(f'http://127.0.0.1:{server.server_port}/', wait_until='networkidle')
                    page.locator('flt-semantics-placeholder').evaluate('(e) => e.click()')
                    click('导入')
                    with page.expect_file_chooser() as chooser:
                        click('导入原生笔记')
                    chooser.value.set_files(args.fixture.resolve())
                    label('更多工具').wait_for()
                    page.wait_for_timeout(1000)
                    click('更多工具')
                    click('文件')
                    click('导出 PDF / 图片')
                    label('第 1 页').wait_for()
                    expect(label('第 2 页')).to_have_count(0)
                    page.wait_for_timeout(1800)
                    shot('desktop-start')
                    report['checks'].append('actual editor export includes PDF and note pages; skips blank page')
                    box = label('第 1 页').bounding_box()
                    assert box
                    page.mouse.move(box['x'] + box['width'] / 2, box['y'] + box['height'] / 2)
                    page.mouse.wheel(1500, 0)
                    label('第 7 页').wait_for()
                    page.wait_for_timeout(1200)
                    shot('desktop-end')
                    report['checks'].append('horizontal scrolling reaches final exported page')
                    with page.expect_download() as download:
                        click('保存文件')
                    artifact = args.output / 'export.pdf'
                    download.value.save_as(artifact)
                    assert artifact.read_bytes().startswith(b'%PDF-')
                    report['checks'].append('real PDF download succeeds after preview scrolling')
                    page.set_viewport_size({'width': 390, 'height': 844})
                    # Export warnings are transient notices; inspect the settled
                    # controls, then exercise them rather than only their bounds.
                    page.wait_for_timeout(6000)
                    visible_page = page.get_by_role('img', name='导出预览').first
                    box = visible_page.bounding_box()
                    assert box
                    page.mouse.move(box['x'] + box['width'] / 2, box['y'] + box['height'] / 2)
                    page.mouse.wheel(1500, 0)
                    label('第 7 页').wait_for()
                    page.wait_for_timeout(1200)
                    shot('mobile-end')
                    for name in ['分享', '保存文件']:
                        bounds = label(name).bounding_box()
                        assert bounds and 0 <= bounds['x'] and bounds['x'] + bounds['width'] <= 390
                        assert 0 <= bounds['y'] and bounds['y'] + bounds['height'] <= 844
                    with page.expect_download() as mobile_download:
                        click('保存文件')
                    mobile_download.value.save_as(args.output / 'mobile-export.pdf')
                    report['checks'].append('narrow viewport keeps delivery controls reachable')
                    report['passed'] = not report['errors']
                except Exception:
                    shot('failure')
                    raise
                finally:
                    context.close()
                    browser.close()
        finally:
            server.shutdown()
            (args.output / 'result.json').write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding='utf-8')
    print(json.dumps(report, ensure_ascii=False))
    if not report['passed']:
        raise SystemExit(1)


if __name__ == '__main__':
    main()
