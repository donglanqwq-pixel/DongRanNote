"""Save a PDF sheet and an editable selection, insert copies, and reopen them."""

from __future__ import annotations

import argparse
import functools
import json
import re
import threading
import zipfile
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
    parser.add_argument('--shortcuts', action='store_true')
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
                        page.locator(f'[aria-label={json.dumps(value, ensure_ascii=False)}]')).or_(
                        page.get_by_role('button', name=re.compile('^' + re.escape(value)))
                    ).first

                def click(value):
                    element = label(value)
                    element.wait_for()
                    expect(element).to_be_enabled()
                    element.scroll_into_view_if_needed()
                    box = element.bounding_box()
                    assert box, value
                    page.mouse.click(box['x'] + box['width'] / 2, box['y'] + box['height'] / 2)
                    page.wait_for_timeout(450)

                def shot(name, move=True):
                    if move:
                        page.mouse.move(2, 2)
                    page.wait_for_timeout(250)
                    page.screenshot(path=str(args.output / f'{name}.png'))
                    (args.output / f'{name}.yml').write_text(page.locator('body').aria_snapshot(), encoding='utf-8')

                def tools():
                    if not label('返回笔记库').count():
                        click('更多工具')

                def workspace():
                    if not label('关闭笔记与页面').count():
                        tools()
                        click('笔记与页面')

                def jump(number):
                    workspace()
                    click('跳转页码')
                    field = page.get_by_role('textbox', name='跳转页码')
                    field.fill(str(number))
                    page.keyboard.press('Enter')
                    page.wait_for_timeout(700)

                def name(value):
                    page.get_by_role('textbox').last.fill(value)
                    click('确定')

                try:
                    page.goto(f'http://127.0.0.1:{server.server_port}/', wait_until='networkidle')
                    page.locator('flt-semantics-placeholder').evaluate('(e) => e.click()')
                    click('导入')
                    with page.expect_file_chooser() as chooser:
                        click('导入原生笔记')
                    chooser.value.set_files(args.fixture.resolve())
                    label('更多工具').wait_for()
                    page.wait_for_timeout(1000)
                    jump(3)
                    click('保存为模板')
                    name('PDF 公式页')
                    if args.shortcuts:
                        jump(1)
                        click('页面导航')
                        label('第 1 页').click(button='right')
                        page.wait_for_timeout(450)
                        shot('desktop-new-page-menu')
                        click('从模板新增')
                    else:
                        click('模板与素材')
                    click('PDF 公式页')
                    shot('desktop-pdf-template')
                    click('插入模板')
                    shot('desktop-template-copy')
                    workspace()
                    click('跳转页码')
                    expect(page.get_by_role('textbox', name='跳转页码')).to_have_value('2' if args.shortcuts else '4')
                    click('关闭笔记与页面')
                    click('撤销')
                    jump(1)
                    click('关闭笔记与页面')
                    # Focus the editable paper, then select its text object.
                    click('移动')
                    page.mouse.click(250, 250)
                    page.keyboard.press('Control+a', delay=60)
                    page.wait_for_timeout(500)
                    click('保存为素材')
                    name('公式片段')
                    workspace()
                    if args.shortcuts:
                        # Saving a selection opens its manager; return to the workspace.
                        if page.get_by_role('dialog').count():
                            click('关闭')
                        click('素材')
                        card = label('公式片段')
                        card.scroll_into_view_if_needed()
                        page.wait_for_timeout(700)
                        box = card.bounding_box()
                        assert box
                        shot('desktop-material-shelf')
                        # Semantics bounds include the whole card. Grab its preview.
                        page.mouse.move(box['x'] + box['width'] / 2, box['y'] + 60)
                        page.mouse.down()
                        page.mouse.move(850, 450, steps=30)
                        page.wait_for_timeout(400)
                        shot('desktop-material-drag', move=False)
                        page.mouse.up()
                        page.wait_for_timeout(800)
                    else:
                        click('模板与素材')
                        click('公式片段')
                        shot('desktop-editable-material')
                        click('插入素材')
                    label('编辑文字').wait_for()
                    shot('desktop-material-copy')
                    report['checks'].append('real PDF sheet saved and inserted as a new page; selected text saved and inserted editable')
                    if args.shortcuts:
                        tools()
                        click('导出可编辑笔记')
                        with page.expect_download() as download:
                            click('保存文件')
                        exported = args.output / 'after-drop.dlnote'
                        download.value.save_as(str(exported))
                        with zipfile.ZipFile(exported) as archive:
                            note_file = next(n for n in archive.namelist() if n.startswith('notebooks/'))
                            note = json.loads(archive.read(note_file))
                        objects = note['pages'][0]['objects']
                        assert len(objects) == 2, objects
                        assert objects[0]['id'] != objects[1]['id']
                        report['checks'].append('new-page menu inserts after page 1; native browser drag creates a second editable object with a new identity')
                        if label('关闭').count():
                            click('关闭')
                    tools()
                    click('返回笔记库')
                    page.reload(wait_until='networkidle')
                    page.locator('flt-semantics-placeholder').evaluate('(e) => e.click()')
                    click('模板与素材')
                    label('PDF 公式页').wait_for()
                    click('素材')
                    label('公式片段').wait_for()
                    page.set_viewport_size({'width': 390, 'height': 844})
                    page.wait_for_timeout(600)
                    shot('mobile-library-material')
                    click('模板')
                    shot('mobile-library-template')
                    label('PDF 公式页').click(button='right')
                    page.wait_for_timeout(450)
                    shot('mobile-template-menu')
                    click('重命名')
                    name('重命名的 PDF 模板')
                    label('重命名的 PDF 模板').wait_for()
                    shot('mobile-template-renamed')
                    label('重命名的 PDF 模板').click(button='right')
                    page.wait_for_timeout(450)
                    click('删除')
                    label('还没有模板').wait_for()
                    shot('mobile-template-trashed')
                    report['checks'].append('narrow card menu renames and moves the template to trash through UI')
                    click('关闭')
                    click('Calculus notebook')
                    label('更多工具').wait_for()
                    page.wait_for_timeout(800)
                    shot('mobile-saved-note')
                    report['checks'].append('reload preserves both categories and notebook changes; narrow manager switches categories and closes')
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
