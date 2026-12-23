import 'dart:io';

import 'package:flutter/foundation.dart' show listEquals;

import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:lightweight_notes/ui/note_screenshot.dart';
import 'package:material_ui/material_ui.dart';

import 'support/font_fixtures.dart';

const _title = '截图入口真实笔记';
const _utilityKey = ValueKey('editor-utility-panel');

Future<LibraryRepository> _openApp(
  WidgetTester tester, {
  Size logicalSize = const Size(1100, 850),
}) async {
  tester.view.devicePixelRatio = 1.5;
  tester.view.physicalSize = logicalSize * 1.5;
  addTearDown(tester.view.reset);
  final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
  await repo.saveSettings({'theme': 'light'});
  final note = await repo.createNotebook(_title);
  await repo.saveNotebook(
    note.copyWith(
      pages: [
        note.pages.first.copyWith(
          objects: [
            NoteObject(
              id: 'screenshot-shape',
              type: ObjectType.shape,
              position: const Offset(110, 210),
              width: 260,
              height: 130,
              color: 0xff253849,
              fillColor: 0xffe8a15a,
              strokeWidth: 3,
            ),
            NoteObject(
              id: 'screenshot-text',
              type: ObjectType.text,
              position: const Offset(120, 365),
              width: 350,
              height: 70,
              text: '合成截图验收',
              fontSize: 28,
              color: 0xff253849,
            ),
            NoteObject(
              id: 'screenshot-ink',
              type: ObjectType.ink,
              position: const Offset(110, 460),
              color: 0xff168c9c,
              strokeWidth: 9,
              points: const [
                InkPoint(0, 25),
                InkPoint(45, 0),
                InkPoint(100, 35),
                InkPoint(165, 10),
                InkPoint(230, 30),
              ],
            ),
          ],
        ),
      ],
    ),
  );
  await tester.pumpWidget(NotesApp(repository: repo));
  await tester.pumpAndSettle();
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    var closed = false;
    final closing = repo.close().whenComplete(() => closed = true);
    for (var i = 0; i < 200 && !closed; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      await tester.runAsync(
        () async => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
    }
    expect(
      closed,
      isTrue,
      reason: 'repository cleanup drains fake and real async',
    );
    await closing;
  });
  return repo;
}

RenderRepaintBoundary _hostBoundary(WidgetTester tester) =>
    tester.renderObject<RenderRepaintBoundary>(
      find
          .descendant(
            of: find.byType(NoteScreenshotHost),
            matching: find.byType(RepaintBoundary),
          )
          .first,
    );

Future<ui.Image> _hostFrame(WidgetTester tester) async => (await tester
    .runAsync(() => _hostBoundary(tester).toImage(pixelRatio: 1.5)))!;

Future<Uint8List> _rgba(WidgetTester tester, ui.Image image) async =>
    (await tester.runAsync(
      () async =>
          (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!.buffer
              .asUint8List(),
    ))!;

Future<void> _save(WidgetTester tester, ui.Image image, String name) async {
  await tester.runAsync(() async {
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    final file = File('artifacts/reports/verification/screenshot-entry/$name.png');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes!.buffer.asUint8List());
  });
}

Future<void> _waitForScreenshot(WidgetTester tester) async {
  for (
    var i = 0;
    i < 80 && find.byType(NoteScreenshotDialog).evaluate().isEmpty;
    i++
  ) {
    await tester.pump(const Duration(milliseconds: 16));
    await tester.runAsync(
      () async => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
  }
  await tester.pumpAndSettle();
  expect(find.byType(NoteScreenshotDialog), findsOneWidget);
}

ui.Image _captured(WidgetTester tester) => tester
    .widget<NoteScreenshotDialog>(find.byType(NoteScreenshotDialog))
    .image;

Future<void> _closeScreenshot(WidgetTester tester) async {
  await tester.tap(find.byTooltip('关闭截图'));
  await tester.pumpAndSettle();
  expect(find.byType(NoteScreenshotDialog), findsNothing);
}

Future<void> _openUtility(WidgetTester tester) async {
  if (find.byTooltip('笔记与页面').evaluate().isEmpty) {
    await tester.ensureVisible(find.byTooltip('更多工具'));
    await tester.tap(find.byTooltip('更多工具'));
    await tester.pumpAndSettle();
  }
  await tester.ensureVisible(find.byTooltip('笔记与页面'));
  await tester.tap(find.byTooltip('笔记与页面'));
  await tester.pumpAndSettle();
  expect(find.byKey(_utilityKey), findsOneWidget);
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final systemFont = File('C:/Windows/Fonts/msyh.ttc');
    final font = await systemFont.exists()
        ? ByteData.sublistView(await systemFont.readAsBytes())
        : await loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf');
    await (FontLoader('sans-serif')..addFont(Future.value(font))).load();
    await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
          rootBundle.load('packages/lucide_icons_flutter/assets/lucide.ttf'),
        ))
        .load();
  });

  testWidgets('screenshot lives only in the editor second toolbar row', (
    tester,
  ) async {
    await _openApp(tester);
    expect(
      find.text('框选截图'),
      findsNothing,
      reason: 'library has no screenshot entry',
    );
    expect(find.byTooltip('框选截图'), findsNothing);
    await tester.tap(find.text(_title));
    await tester.pumpAndSettle();
    expect(find.byType(EditorScreen), findsOneWidget);
    tester
        .widget<NoteCanvas>(find.byType(NoteCanvas))
        .viewport
        .setTransform(scale: .85, translation: const Offset(300, 55));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('更多工具'));
    await tester.pumpAndSettle();
    final screenshot = find.byTooltip('框选截图');
    expect(screenshot.hitTestable(), findsOneWidget);
    final file = tester.getCenter(find.byTooltip('文件'));
    final camera = tester.getCenter(screenshot);
    final pages = tester.getCenter(find.byTooltip('笔记与页面'));
    expect(camera.dy, closeTo(file.dy, 1));
    expect(camera.dy, closeTo(pages.dy, 1));
    expect(camera.dx, greaterThan(file.dx));
    expect(camera.dx, lessThan(pages.dx));
    final reference = await _hostFrame(tester);
    addTearDown(reference.dispose);
    await _save(tester, reference, 'editor-toolbar-second-row');
    final expected = await _rgba(tester, reference);
    double opacity() => tester
        .widget<FadeTransition>(
          find.byKey(const ValueKey('editor-controls-fade')),
        )
        .opacity
        .value;
    await tester.tap(screenshot);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 110));
    expect(opacity(), inExclusiveRange(0, 1));
    expect(find.byType(NoteScreenshotDialog), findsNothing);
    await _waitForScreenshot(tester);
    expect(opacity(), 0);
    final captured = _captured(tester);
    expect((captured.width, captured.height), (1650, 1275));
    final actual = await _rgba(tester, captured);
    for (var y = 400; y < 1100; y += 47) {
      final start = (y * captured.width + 250) * 4;
      expect(
        actual.sublist(start, start + 1100 * 4),
        expected.sublist(start, start + 1100 * 4),
        reason:
            'document pixels are frozen without selection or delivery controls',
      );
    }
    final gesture = await tester.startGesture(const Offset(300, 220));
    await gesture.moveTo(const Offset(800, 620));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.byTooltip('分享').hitTestable(), findsOneWidget);
    final selected = await _hostFrame(tester);
    addTearDown(selected.dispose);
    await _save(tester, selected, 'editor-toolbar-screenshot-selection');
    await _closeScreenshot(tester);
    expect(screenshot.hitTestable(), findsOneWidget);
    await _openUtility(tester);
    expect(
      find.descendant(
        of: find.byKey(_utilityKey),
        matching: find.byTooltip('框选截图'),
      ),
      findsNothing,
      reason: 'workspace has no duplicate screenshot entry',
    );
    await tester.tap(screenshot);
    await _waitForScreenshot(tester);
    final clean = _captured(tester);
    await _save(tester, clean, 'editor-clean');
    expect(
      listEquals(await _rgba(tester, clean), actual),
      isTrue,
      reason: 'open panel must not change any captured pixel',
    );
    await tester.tap(find.byTooltip('关闭截图'));
    var fadingIn = false;
    for (int i = 0; i < 36 && opacity() < 1; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      if (opacity() > 0 && opacity() < 1) fadingIn = true;
    }
    expect(fadingIn, isTrue);
    await tester.pumpAndSettle();
    expect(opacity(), 1);
    expect(find.byTooltip('关闭笔记与页面').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
