import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/interaction.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/platform/close_guard.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/crop_dialog.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

import 'support/font_fixtures.dart';

class _Clipboard {
  String revision = 'system:1';
  Object? content;
  Completer<Object?>? pending;
  Completer<String>? metadata;
  int reads = 0;
  Future<Object?> handle(MethodCall call) async => switch (call.method) {
    'clipboardRevision' => await (metadata?.future ?? Future.value(revision)),
    'clipboardContent' => await _read(),
    _ => null,
  };
  Future<Object?> _read() async {
    reads++;
    return pending == null ? content : await pending!.future;
  }
}

void main() {
  const channel = MethodChannel('lightweight_notes/files');
  late _Clipboard clipboard;
  setUp(() {
    clipboard = _Clipboard();
    EditorController.sharedClipboard.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, clipboard.handle);
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    EditorController.sharedClipboard.clear();
  });

  Future<
    ({
      LibraryRepository repo,
      EditorController editor,
      dynamic state,
      GlobalKey boundary,
    })
  >
  open(
    WidgetTester tester, {
    double width = 1100,
    bool dark = false,
    bool visual = false,
    bool shapeAssist = true,
  }) async {
    tester.view.physicalSize = Size(width, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    if (visual) {
      await tester.runAsync(() async {
        await (FontLoader('NotoSansSC')
              ..addFont(loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf')))
            .load();
        await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
              rootBundle.load(
                'packages/lucide_icons_flutter/assets/lucide.ttf',
              ),
            ))
            .load();
      });
    }
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    if (!shapeAssist) await repo.saveSettings({'shapeAssist': false});
    final note = Notebook(
      id: 'latest-clipboard',
      title: '统一粘贴',
      pages: [
        NotePage(
          id: 'first',
          objects: [
            NoteObject(
              id: 'source',
              type: ObjectType.shape,
              position: const Offset(160, 210),
              width: 80,
              height: 80,
            ),
          ],
        ),
        NotePage(id: 'second'),
      ],
    );
    await repo.saveNotebook(note);
    final boundary = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildNoteTheme(dark ? Brightness.dark : Brightness.light),
          builder: (_, child) => MediaQuery(
            data: MediaQueryData(
              size: Size(width, 900),
              padding: const EdgeInsets.only(top: 44, bottom: 34),
              textScaler: TextScaler.linear(visual ? 1.6 : 1),
            ),
            child: child!,
          ),
          home: EditorScreen(repository: repo, notebook: note),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final editor = tester.widget<NoteCanvas>(find.byType(NoteCanvas)).editor;
    editor.selectIds(['source']);
    await tester.pumpAndSettle();
    final state = tester.state(find.byType(EditorScreen)) as dynamic;
    state.copySelection();
    await tester.pumpAndSettle();
    return (repo: repo, editor: editor, state: state, boundary: boundary);
  }

  Future<void> close(WidgetTester tester, LibraryRepository repo) async {
    // Flush inside the widget test's FakeAsync zone; an asynchronous test
    // teardown cannot advance the save microtasks created by the editor.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await repo.close();
  }

  for (final entry in ['secondary', 'shortcut']) {
    testWidgets(
      '$entry pastes newer system text directly without source menu',
      (tester) async {
        final app = await open(tester);
        clipboard.revision = 'system:2';
        clipboard.content = {'text': '后来复制的文字', 'revision': 'system:2'};
        if (entry == 'secondary') {
          await tester.tap(find.byTooltip('更多工具'));
          await tester.pumpAndSettle();
          final paste = find.descendant(
            of: find.byKey(const ValueKey('toolbar-secondary-actions')),
            matching: find.byTooltip('粘贴'),
          );
          await tester.tap(paste);
        } else {
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        }
        await tester.pumpAndSettle();
        expect(clipboard.reads, 1);
        expect(app.editor.page.objects, hasLength(2));
        expect(app.editor.page.objects.last.text, '后来复制的文字');
        expect(find.text('粘贴对象'), findsNothing);
        expect(find.text('粘贴系统图片 / 文字'), findsNothing);
        app.editor.undo();
        expect(app.editor.page.objects.single.id, 'source');
        expect(tester.takeException(), isNull);
        await close(tester, app.repo);
      },
    );
  }

  testWidgets('window close waits for pending copy and exposes pending work', (
    tester,
  ) async {
    final app = await open(tester);
    await app.repo.flushOrThrow();
    clipboard.metadata = Completer<String>();
    app.state.copySelection();
    await tester.pump();
    expect(appCloseGuards.hasPendingChanges, true);
    var completed = false;
    final closing = appCloseGuards.prepareToClose().then(
      (_) => completed = true,
    );
    await tester.pump();
    expect(completed, false);
    clipboard.metadata!.complete(clipboard.revision);
    await tester.pumpAndSettle();
    await closing;
    expect(completed, true);
    expect(appCloseGuards.hasPendingChanges, false);
    await close(tester, app.repo);
  });

  testWidgets(
    'clipboard image inserts original bytes without crop or route menu',
    (tester) async {
      final app = await open(tester);
      final bytes = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
      );
      clipboard.revision = 'system:2';
      clipboard.content = {
        'image': {'name': 'clipboard.png', 'data': bytes},
        'text': 'https://ignored.test/image.png',
        'revision': 'system:2',
      };
      final pending = app.state.pasteLatest() as Future<void>;
      await tester.pumpAndSettle();
      await tester.runAsync(() => pending);
      await tester.pumpAndSettle();
      expect(app.editor.page.objects, hasLength(2));
      final image = app.editor.page.objects.last;
      expect(image.type, ObjectType.image);
      expect(await app.repo.readAsset(image.assetId!), bytes);
      expect(find.byType(CropDialog), findsNothing);
      app.editor.undo();
      expect(app.editor.page.objects.single.id, 'source');
      expect(tester.takeException(), isNull);
      await close(tester, app.repo);
    },
  );

  for (final interruption in [
    'page round-trip',
    'new copy',
    'background',
    'permission alert',
    'new pen stroke',
  ]) {
    testWidgets('pending paste handles $interruption without late insertion', (
      tester,
    ) async {
      final app = await open(
        tester,
        shapeAssist: interruption != 'new pen stroke',
      );
      if (interruption == 'new pen stroke') {
        app.state.setPencil(InputTool.pen);
        app.editor.clearSelection();
        await tester.pumpAndSettle();
      }
      clipboard.revision = 'system:2';
      clipboard.pending = Completer<Object?>();
      final pending = app.state.pasteLatest() as Future<void>;
      await tester.pump();
      TestGesture? pencil;
      if (interruption == 'page round-trip') {
        app.editor.setPage(1);
        app.editor.setPage(0);
      } else if (interruption == 'new copy') {
        app.state.copySelection();
      } else if (interruption == 'background') {
        // Send the platform event so Flutter synthesizes inactive and hidden.
        for (final state in [
          AppLifecycleState.paused,
          AppLifecycleState.resumed,
        ]) {
          await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
            SystemChannels.lifecycle.name,
            SystemChannels.lifecycle.codec.encodeMessage(state.toString()),
            (_) {},
          );
        }
      } else if (interruption == 'permission alert') {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
      } else {
        final canvas = tester.state<NoteCanvasState>(find.byType(NoteCanvas));
        final origin = canvas.pageToScreen(const Offset(300, 400));
        expect(canvas.screenToPage(origin), const Offset(300, 400));
        pencil = await tester.startGesture(
          tester.getTopLeft(find.byType(NoteCanvas)) + origin,
          pointer: 99,
          kind: PointerDeviceKind.stylus,
        );
        await pencil.moveBy(
          const Offset(35, 20),
          timeStamp: const Duration(milliseconds: 30),
        );
        await tester.pump();
        expect(
          tester
              .widget<NoteCanvas>(find.byType(NoteCanvas))
              .coordinator
              .isPencilDown,
          true,
        );
      }
      clipboard.pending!.complete({
        'text': 'paste after permission',
        'revision': 'system:2',
      });
      await tester.pumpAndSettle();
      await pending;
      await tester.pumpAndSettle();
      expect(
        app.editor.page.objects.length,
        interruption == 'permission alert' ? 2 : 1,
      );
      expect(tester.takeException(), isNull);
      if (pencil != null) {
        await pencil.up(timeStamp: const Duration(milliseconds: 60));
        await tester.pumpAndSettle();
        expect(
          app.editor.page.objects.where((o) => o.type == ObjectType.ink),
          hasLength(1),
          reason: jsonEncode(
            app.editor.page.objects.map((o) => o.toJson()).toList(),
          ),
        );
        expect(
          app.editor.page.objects.where((o) => o.type == ObjectType.text),
          isEmpty,
        );
      }
      await close(tester, app.repo);
    });
  }

  for (final width in [390.0, 1100.0]) {
    for (final dark in [false, true]) {
      testWidgets('direct paste toolbar visual $width dark=$dark', (
        tester,
      ) async {
        final app = await open(tester, width: width, dark: dark, visual: true);
        final more = find.byTooltip('更多工具');
        await tester.ensureVisible(more);
        await tester.tap(more);
        await tester.pumpAndSettle();
        final paste = find.descendant(
          of: find.byKey(const ValueKey('toolbar-secondary-actions')),
          matching: find.byTooltip('粘贴'),
        );
        expect(paste, findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.runAsync(() async {
          final image =
              await (app.boundary.currentContext!.findRenderObject()
                      as RenderRepaintBoundary)
                  .toImage();
          final raw = (await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          ))!;
          final encoded = img.encodeJpg(
            img.Image.fromBytes(
              width: image.width,
              height: image.height,
              bytes: raw.buffer,
              bytesOffset: raw.offsetInBytes,
              numChannels: 4,
            ),
            quality: 84,
          );
          final file = File(
            'artifacts/reports/verification/latest-clipboard-20261116/toolbar-${width.toInt()}-${dark ? 'dark' : 'light'}.jpg',
          );
          await file.parent.create(recursive: true);
          await file.writeAsBytes(encoded);
          image.dispose();
        });
        await close(tester, app.repo);
      });
    }
  }

  testWidgets(
    'leaving waits for copy metadata and next notebook pastes editable objects',
    (tester) async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final original = await repo.createNotebook('复制来源');
      await repo.saveNotebook(
        original.copyWith(
          pages: [
            original.pages.first.copyWith(
              objects: [
                NoteObject(
                  id: 'cross-note-source',
                  type: ObjectType.shape,
                  position: const Offset(60, 80),
                  width: 70,
                  height: 70,
                ),
              ],
            ),
          ],
        ),
      );
      await repo.createNotebook('粘贴目标');
      await tester.pumpWidget(NotesApp(repository: repo));
      await tester.pumpAndSettle();
      await tester.tap(find.text('复制来源'));
      await tester.pumpAndSettle();
      final first = tester.state(find.byType(EditorScreen)) as dynamic;
      first.editor.selectIds(['cross-note-source']);
      await tester.pumpAndSettle();
      final metadata = Completer<String>();
      clipboard.metadata = metadata;
      first.copySelection();
      await tester.pump();
      final leaving = first.leave() as Future<void>;
      await tester.pump();
      expect(find.byType(EditorScreen), findsOneWidget);
      expect(
        ModalRoute.of(tester.element(find.byType(EditorScreen)))?.popDisposition,
        RoutePopDisposition.doNotPop,
      );
      metadata.complete(clipboard.revision);
      clipboard.metadata = null;
      await tester.pumpAndSettle();
      await leaving;
      await tester.pumpAndSettle();
      expect(find.byType(EditorScreen), findsNothing);
      await tester.tap(find.text('粘贴目标'));
      await tester.pumpAndSettle();
      final second = tester.state(find.byType(EditorScreen)) as dynamic;
      final pasting = second.pasteLatest() as Future<void>;
      await tester.pumpAndSettle();
      await pasting;
      expect(second.editor.page.objects, hasLength(1));
      expect(second.editor.page.objects.single.type, ObjectType.shape);
      expect(second.editor.page.objects.single.id, isNot('cross-note-source'));
      expect(clipboard.reads, 0);
      expect(tester.takeException(), isNull);
      await close(tester, repo);
    },
  );
}
