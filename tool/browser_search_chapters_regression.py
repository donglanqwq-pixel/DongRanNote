"""Search and navigate a real editable note in an isolated Edge session."""

from __future__ import annotations

import argparse
import functools
import json
import re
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
    parser.add_argument('--outline-fixture', type=Path)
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
                page.set_default_timeout(25000)
                page.on('pageerror', lambda error: report['errors'].append(str(error)))

                def label(value):
                    return page.get_by_role('button', name=value, exact=True).or_(
                        page.get_by_text(value, exact=True)).or_(
                        page.locator(f'[aria-label={json.dumps(value, ensure_ascii=False)}]')).or_(
                        page.get_by_role('button', name=re.compile(re.escape(value)))
                    ).first

                def click(value):
                    element = label(value)
                    element.wait_for()
                    expect(element).to_be_enabled()
                    box = element.bounding_box()
                    assert box, value
                    page.mouse.click(box['x'] + box['width'] / 2, box['y'] + box['height'] / 2)
                    page.wait_for_timeout(450)

                def shot(name):
                    page.screenshot(path=str(args.output / f'{name}.png'))
                    (args.output / f'{name}.yml').write_text(page.locator('body').aria_snapshot(), encoding='utf-8')

                def tools():
                    if not label('返回笔记库').count():
                        click('更多工具')

                try:
                    page.goto(f'http://127.0.0.1:{server.server_port}/', wait_until='networkidle')
                    page.locator('flt-semantics-placeholder').evaluate('(e) => e.click()')
                    if args.outline_fixture:
                        click('导入')
                        with page.expect_file_chooser() as chooser:
                            click('导入 PDF')
                        chooser.value.set_files(args.outline_fixture.resolve())
                        label('更多工具').wait_for()
                        page.wait_for_timeout(1000)
                        tools()
                        click('笔记与页面')
                        click('章节目录')
                        label('Chapter one 第 1 页').wait_for()
                        label('Nested section 第 2 页').wait_for()
                        shot('pdf-import-outline')
                        click('Nested section 第 2 页')
                        click('跳转页码')
                        expect(page.get_by_role('textbox', name='跳转页码')).to_have_value('2')
                        page.keyboard.press('Enter')
                        page.wait_for_timeout(600)
                        shot('pdf-import-outline-target')
                        report['checks'].append('real PDF import preserves nested outline and navigates to page two')
                    else:
                        click('导入')
                        with page.expect_file_chooser() as chooser:
                            click('导入原生笔记')
                        chooser.value.set_files(args.fixture.resolve())
                        label('更多工具').wait_for()
                        page.wait_for_timeout(1200)
                        tools()
                        click('返回笔记库')
                        click('搜索')
                        page.get_by_role('textbox').fill('Green')
                        page.locator('[aria-label*="6 处匹配" ]').first.wait_for()
                        expect(label('0 项')).to_have_count(0)
                        shot('desktop-results')
                        report['checks'].append('real PDF extraction and text search return all six occurrences')
                        target = label('第 3 页 · PDF')
                        for _ in range(4):
                            if target.count() and target.is_visible():
                                break
                            page.mouse.move(800, 650)
                            page.mouse.wheel(0, 400)
                            page.wait_for_timeout(250)
                        click('第 3 页 · PDF')
                        page.get_by_text('5 / 6', exact=True).wait_for()
                        page.wait_for_timeout(1600)
                        shot('desktop-pdf-highlight')
                        click('下一个匹配')
                        page.get_by_text('6 / 6', exact=True).wait_for()
                        click('上一个匹配')
                        page.get_by_text('5 / 6', exact=True).wait_for()
                        report['checks'].append('PDF hit opens target page; previous and next preserve the result set')
                        click('关闭搜索定位')
                        tools()
                        click('笔记与页面')
                        click('章节目录')
                        label('基础与公式').wait_for()
                        label('例题与推导').wait_for()
                        shot('desktop-chapters')
                        click('例题与推导')
                        page.wait_for_timeout(800)
                        shot('desktop-chapter-target')
                        click('关闭笔记与页面')
                        click('返回笔记库')
                        page.set_viewport_size({'width': 390, 'height': 844})
                        page.locator('[aria-label*="6 处匹配" ]').first.wait_for()
                        page.wait_for_timeout(600)
                        shot('mobile-results')
                        click('第 1 页 · 文字')
                        page.get_by_text('1 / 6', exact=True).wait_for()
                        page.wait_for_timeout(800)
                        shot('mobile-highlight')
                        for name in ['上一个匹配', '下一个匹配', '关闭搜索定位']:
                            box = label(name).bounding_box()
                            assert box and 0 <= box['x'] and box['x'] + box['width'] <= 390, name
                            assert 0 <= box['y'] and box['y'] + box['height'] <= 844, name
                        click('关闭搜索定位')
                        tools()
                        click('笔记与页面')
                        click('章节目录')
                        shot('mobile-chapters')
                        click('例题与推导')
                        page.wait_for_timeout(400)
                        report['checks'].append('nested chapter navigation and narrow-screen controls remain operable')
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




