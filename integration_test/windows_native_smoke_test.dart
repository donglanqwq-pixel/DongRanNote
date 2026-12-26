import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/platform/window_lifecycle_io.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:material_ui/material_ui.dart';

import '../test/support/library_actions.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    // The Windows runner shows the window after its first frame. Let the OS
    // request accessibility before testWidgets counts outstanding handles.
    final policy = binding.framePolicy;
    binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
    try {
      runApp(const SizedBox.shrink());
      await binding.waitUntilFirstFrameRasterized.timeout(
        const Duration(seconds: 10),
      );
    } finally {
      binding.framePolicy = policy;
    }
  });

  testWidgets('Windows engine, native bridge, editor and disk reopen', (
    tester,
  ) async {
    final directory = Platform.environment['DONRANNOTE_DATA_DIR'];
    expect(Platform.isWindows, true);
    expect(
      directory,
      isNotEmpty,
      reason: 'Run through tool/test_windows_engine.ps1, never user storage',
    );
    final root = Directory(directory!).absolute;
    expect(
      root.path.replaceAll('\\', '/'),
      anyOf(
        contains('/build/tool-temp/windows-native-engine/'),
        contains('/build/verification/'),
      ),
    );
    const files = MethodChannel('lightweight_notes/files');
    final capabilities = await files.invokeMapMethod<String, Object?>(
      'capabilities',
    );
    expect(capabilities?['clipboardImage'], true);
    expect(await files.invokeListMethod<Object?>('getPendingFiles'), isEmpty);

    var repo = await LibraryRepository.open();
    final note = await repo.createNotebook('原生 Windows 验收');
    final marked = note.copyWith(
      pages: [
        note.pages.first.copyWith(
          objects: [
            NoteObject(
              id: 'native-smoke-text',
              type: ObjectType.text,
              text: '原生窗口 · 纸与笔',
              position: const Offset(70, 90),
              width: 260,
              height: 55,
              fontSize: 22,
            ),
          ],
        ),
        ...note.pages.skip(1),
      ],
    );
    await repo.saveNotebook(marked);
    await repo.flushOrThrow();
    installWindowCloseHandler(
      prepareToClose: () async {
        await repo.flushOrThrow();
        return true;
      },
      // The isolated host mounts NotesApp without a background runtime.
      closeSync: () async {},
      hasPendingChanges: () => repo.hasUnsavedChanges,
    );
    final boundary = GlobalKey();
    Future<void> capture(String name) async {
      final image =
          await (boundary.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary)
              .toImage();
      try {
        final pixels = await image.toByteData(format: ui.ImageByteFormat.png);
        await File('${root.parent.path}/$name.png')
            .writeAsBytes(pixels!.buffer.asUint8List());
      } finally {
        image.dispose();
      }
    }

    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: NotesApp(repository: repo),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('app-brand-icon')), findsOneWidget);
    await tester.tap(find.text(note.title).first);
    await tester.pumpAndSettle();
    expect(find.byType(NoteCanvas), findsOneWidget);
    expect(tester.takeException(), isNull);
    await capture('windows-engine-editor');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(NoteCanvas), findsNothing);
    await tester.tap(find.byTooltip('列表视图'));
    await tester.pumpAndSettle();
    final button = find.descendant(
      of: find.byKey(ValueKey('note-row-${note.id}')),
      matching: find.byTooltip('笔记操作'),
    );
    await tapHoveredLibraryMenu(tester, button);
    final menu = find.byKey(const ValueKey('card-menu-items'));
    final source = find.byKey(const ValueKey('card-menu-live-source'));
    expect(tester.getRect(menu).top, greaterThan(tester.getRect(source).bottom));
    await capture('windows-engine-list-menu');
    await tester.tap(find.descendant(of: menu, matching: find.text('收藏')));
    await tester.pumpAndSettle();
    await repo.flushOrThrow();
    expect(repo.catalogEntry(note.id)!.favorite, isTrue);
    await tester.tap(find.byTooltip('网格视图'));
    await tester.pumpAndSettle();
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    for (final theme in ['light', 'dark']) {
      await repo.saveSettings({'theme': theme});
      for (final narrow in [false, true]) {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = narrow
            ? const Size(390, 844)
            : const Size(1100, 850);
        tester.platformDispatcher.textScaleFactorTestValue = narrow ? 1.6 : 1;
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text(note.title), findsWidgets);
        await capture(
          'windows-engine-library-$theme-${narrow ? 'narrow-large' : 'wide'}',
        );
      }
    }
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    await repo.close();
    repo = await LibraryRepository.open();
    final reloaded = await repo.loadNotebook(note.id);
    expect(reloaded.favorite, isTrue);
    expect(reloaded.pages.first.objects.single.text, '原生窗口 · 纸与笔');
    await repo.close();
  });
}
