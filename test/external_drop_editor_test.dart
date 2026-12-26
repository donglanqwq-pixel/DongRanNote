import 'dart:io';

import 'package:flutter/rendering.dart';
import 'package:image/image.dart' as img;

import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart'
    show LogicalKeyboardKey, Uint8List, FontLoader;
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/platform/external_drop_payload.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

import 'support/drop_channel.dart';
import 'support/font_fixtures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await (FontLoader(
      'sans-serif',
    )..addFont(loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf'))).load();
  });
  test(
    'image and Markdown storage format failures retain their original error',
    () async {
      final store = _AssetFailureStore();
      final repo = await LibraryRepository.open(store: store);
      final media = MediaService(repo);
      store.rejectAssets = true;
      final bytes = Uint8List.fromList(
        img.encodePng(img.Image(width: 2, height: 2)),
      );
      await expectLater(
        media.importImage(
          bytes,
          'valid.png',
          dropPixelLimit: ExternalDropPayload.maxImagePixels,
        ),
        throwsA(same(store.failure)),
      );
      await expectLater(
        media.importDroppedPaper(
          Uint8List.fromList('# Valid'.codeUnits),
          'valid.md',
        ),
        throwsA(same(store.failure)),
      );
      media.dispose();
      await repo.close();
    },
  );

  testWidgets('12MP image drop preserves the full original and one-step undo', (
    tester,
  ) async {
    Uint8List? bytes;
    await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      ui.Canvas(recorder)
          .drawColor(const ui.Color(0xff356ba0), ui.BlendMode.src);
      final picture = recorder.endRecording();
      final image = await picture.toImage(4032, 3024);
      bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!.buffer
          .asUint8List();
      image.dispose();
      picture.dispose();
    });
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final note = await repo.createNotebook('原图拖入');
    final channel = DropTestChannel(tester.binding);
    await tester.pumpWidget(
      MaterialApp(
        home: EditorScreen(repository: repo, notebook: note),
      ),
    );
    await tester.pumpAndSettle();
    final point = tester.getCenter(find.byType(NoteCanvas));
    final call = channel.call;

    final location = {'x': point.dx, 'y': point.dy};
    expect(await call('dropBegin', location), true);
    Object? result;
    final drop = call('dropBatch', [
      {...location, 'bytes': bytes!},
    ]).then((value) => result = value);
    for (var i = 0; i < 150 && result == null; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
    }
    expect(
      result,
      isNotNull,
      reason: 'drop completes without blocking the frame loop',
    );
    await drop;
    await tester.pumpAndSettle();
    expect(result, true);
    final editor = tester.widget<NoteCanvas>(find.byType(NoteCanvas)).editor;
    final object = editor.page.objects.single;
    expect(object.type, ObjectType.image);
    expect(await repo.readAsset(object.assetId!), orderedEquals(bytes!));
    editor.undo();
    expect(editor.page.objects, isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await repo.close();
  });

  testWidgets(
    'corrupt signed image and Markdown do not discard valid text; all bad is no edit',
    (tester) async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final note = await repo.createNotebook('mixed');
      final channel = DropTestChannel(tester.binding);
      await tester.pumpWidget(
        RepaintBoundary(
          key: const ValueKey('mixed-drop-evidence'),
          child: MaterialApp(
            theme: ThemeData(fontFamily: 'sans-serif'),
            home: EditorScreen(repository: repo, notebook: note),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final editor = tester.widget<NoteCanvas>(find.byType(NoteCanvas)).editor;
      final point = tester.getCenter(find.byType(NoteCanvas));
      final location = {'x': point.dx, 'y': point.dy};
      // PNG signature is correct, but the image has no valid body.
      final corrupt = Uint8List.fromList([137, 80, 78, 71, 13, 10, 26, 10]);
      Future<Object?> deliver(List<Map<String, Object>> items) async {
        expect(await channel.call('dropBegin', location), true);
        Object? result;
        final pending = channel
            .call('dropBatch', items)
            .then((value) => result = value);
        for (var i = 0; i < 150 && result == null; i++) {
          await tester.pump(const Duration(milliseconds: 20));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
        }
        await pending;
        await tester.pumpAndSettle();
        return result;
      }

      expect(
        await deliver([
          {...location, 'text': 'first'},
          {
            ...location,
            'name': 'fake.png',
            'bytes': Uint8List.fromList([1, 2, 3]),
          },
          {...location, 'name': 'broken.png', 'bytes': corrupt},
          {
            ...location,
            'name': 'broken.md',
            'bytes': Uint8List.fromList([255]),
            'document': true,
          },
          {...location, 'text': 'last'},
        ]),
        true,
      );
      expect(editor.page.objects.map((object) => object.text), [
        'first',
        'last',
      ]);
      expect(find.textContaining('部分内容未导入'), findsOneWidget);
      expect(find.textContaining('仅支持 PNG'), findsOneWidget);
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey('mixed-drop-evidence')),
      );
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 1);
        try {
          final bytes = (await image.toByteData(
            format: ui.ImageByteFormat.png,
          ))!.buffer.asUint8List();
          final path = File(
            'artifacts/reports/verification/cleanup-bridges2/mixed-drop.jpg',
          );
          await path.writeAsBytes(
            img.encodeJpg(img.decodePng(bytes)!, quality: 80),
          );
        } finally {
          image.dispose();
        }
      });
      editor.undo();
      expect(editor.page.objects, isEmpty);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(
        await deliver([
          {...location, 'name': 'broken.png', 'bytes': corrupt},
          {
            ...location,
            'name': 'fake.png',
            'bytes': Uint8List.fromList([1, 2, 3]),
          },
        ]),
        false,
      );
      expect(editor.page.objects, isEmpty);
      expect(find.textContaining('仅支持 PNG'), findsOneWidget);
      expect(find.textContaining('broken.png'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    },
  );

  testWidgets(
    'external drop uses page coordinates, batch undo, cancels late page switch',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(768, 1024));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final repository = await LibraryRepository.open(
        store: MemoryKeyValueStore(),
      );
      final note = Notebook(
        id: 'drop-note',
        title: 'Drop',
        pages: [
          NotePage(id: 'a'),
          NotePage(id: 'b'),
        ],
      );
      await repository.saveNotebook(note);
      final channel = DropTestChannel(tester.binding);
      await tester.pumpWidget(
        MaterialApp(
          home: EditorScreen(repository: repository, notebook: note),
        ),
      );
      await tester.pumpAndSettle();
      final state = tester.state<NoteCanvasState>(find.byType(NoteCanvas));
      final editor = tester.widget<NoteCanvas>(find.byType(NoteCanvas)).editor;
      final position = tester.getCenter(find.byType(NoteCanvas));
      final expected = state.dropTarget(position)!.point;
      final call = channel.call;

      final location = {'x': position.dx, 'y': position.dy};
      expect(await call('dropBegin', location), true);
      expect(
        await call('dropBatch', [
          {...location, 'text': '冬闲'},
          {...location, 'text': '记录'},
        ]),
        true,
      );
      expect(editor.page.objects.length, 2);
      expect(editor.page.objects.first.position, expected);
      editor.undo();
      expect(editor.page.objects, isEmpty);
      expect(await call('dropBegin', location), true);
      editor.setPage(1);
      editor.setPage(0);
      await call('dropBatch', [
        {...location, 'text': '不得迟到'},
      ]);
      expect(editor.notebook.pages.every((p) => p.objects.isEmpty), true);
      expect(await call('dropBegin', location), true);
      expect(
        await call('dropBatch', [
          {...location, 'text': '保留有效文字'},
          {
            ...location,
            'bytes': Uint8List.fromList([0x42, 0x4d]),
          },
        ]),
        true,
      );
      expect(editor.page.objects.single.text, '保留有效文字');
      editor.undo();
      expect(editor.notebook.pages.every((p) => p.objects.isEmpty), true);
      // The preceding page round-trip now animates. Finish it before setting
      // the explicit viewport used to target the second page in this fixture.
      await tester.pumpAndSettle();
      final viewport = tester
          .widget<NoteCanvas>(find.byType(NoteCanvas))
          .viewport;
      viewport.setTransform(
        scale: 1,
        rotation: 0,
        translation: Offset(0, -editor.notebook.pages.first.height - 24),
      );
      await tester.pump();
      final secondTarget = state.dropTarget(position)!;
      expect(secondTarget.pageIndex, 1);
      expect(await call('dropBegin', location), true);
      await call('dropBatch', [
        {...location, 'text': '第二页落点'},
      ]);
      expect(editor.page.id, 'b');
      expect(editor.page.objects.single.position, secondTarget.point);
      expect(editor.notebook.pages.first.objects, isEmpty);
      editor.undo();
      expect(editor.notebook.pages.every((p) => p.objects.isEmpty), true);
      // The system provider has begun but its payload is still asynchronous.
      // Opening settings must invalidate it, including after closing settings.
      Future<void> openWorkspaceSettings() async {
        final workspace = find.byTooltip('笔记与页面');
        if (workspace.evaluate().isEmpty) {
          await tester.tap(find.byTooltip('更多工具'));
          await tester.pumpAndSettle();
        }
        await tester.ensureVisible(workspace);
        await tester.tap(workspace);
        await tester.pumpAndSettle();
        final settings = find.descendant(
          of: find.byKey(const ValueKey('editor-utility-panel')),
          matching: find.byTooltip('设置'),
        );
        await tester.ensureVisible(settings);
        await tester.tap(settings);
        await tester.pumpAndSettle();
      }

      expect(await call('dropBegin', location), true);
      await openWorkspaceSettings();
      await call('dropBatch', [
        {...location, 'text': '设置背后不得插入'},
      ]);
      expect(editor.notebook.pages.every((p) => p.objects.isEmpty), true);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(await call('dropBegin', location), true);
      await openWorkspaceSettings();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await call('dropBatch', [
        {...location, 'text': '设置关闭也不得复活'},
      ]);
      expect(editor.notebook.pages.every((p) => p.objects.isEmpty), true);

      // A source app can keep focus while dropping into the visible editor.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pumpAndSettle();
      expect(await call('dropBegin', location), true);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(
        await call('dropBatch', [
          {...location, 'text': '分屏拖入'},
        ]),
        true,
      );
      expect(editor.page.objects.single.text, '分屏拖入');
      editor.undo();
      expect(editor.notebook.pages.every((p) => p.objects.isEmpty), true);

      expect(await call('dropBegin', location), true);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await call('dropBatch', [
        {...location, 'text': '恢复后不得迟到'},
      ]);
      expect(editor.notebook.pages.every((p) => p.objects.isEmpty), true);
      // An active dialog never drops into the note behind it.
      showDialog<void>(
        context: state.context,
        builder: (_) => const AlertDialog(content: Text('dialog')),
      );
      await tester.pumpAndSettle();
      expect(await call('dropBegin', location), false);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await repository.close();
    },
  );
}

class _AssetFailureStore extends MemoryKeyValueStore {
  bool rejectAssets = false;
  final failure = const FormatException(
    'Injected asset storage format failure',
  );
  @override
  Future<void> commit(
    Map<String, Uint8List> writes, {
    Set<String> deletes = const {},
  }) {
    if (rejectAssets && writes.keys.any((key) => key.startsWith('asset/'))) {
      throw failure;
    }
    return super.commit(writes, deletes: deletes);
  }
}
