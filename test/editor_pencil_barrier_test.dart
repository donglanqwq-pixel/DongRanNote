import 'support/test_view.dart';

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/interaction.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/platform/close_guard.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('lightweight_notes/pencil_samples');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  for (final command in [
    'tool',
    'shape',
    'brush',
    'settings',
    'page-next',
    'undo',
    'close-guard',
    'background',
  ]) {
    testWidgets('completed Pencil history settles before $command', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.useView(const Size(2200, 1800), pixelRatio: 2);
      final gate = Completer<Map<String, Object>>();
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'claimStroke') {
          return {'status': 'ok', 'epoch': 1, 'token': 1};
        }
        if (call.method == 'takeStroke') return gate.future;
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final note = await repo.createNotebook('完整输入门闩');
      await repo.saveSettings({'smartErase': false, 'shapeAssist': false});
      await tester.pumpWidget(
        MaterialApp(
          home: EditorScreen(
            repository: repo,
            notebook: note.copyWith(
              pages: [
                NotePage(id: 'a', width: 1000, height: 1000),
                NotePage(id: 'b', width: 1000, height: 1000),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final canvas = tester.widget<NoteCanvas>(find.byType(NoteCanvas));
      final dynamic state = tester.state(find.byType(EditorScreen));
      if (command == 'page-next') {
        await tester.tap(find.byTooltip('更多工具'));
        await tester.pumpAndSettle();
      }
      canvas.viewport.setTransform(
        scale: 1,
        rotation: 0,
        translation: Offset.zero,
      );
      await tester.pump();
      await tester.sendEventToBinding(
        const PointerDownEvent(
          pointer: 1,
          device: 101,
          kind: PointerDeviceKind.stylus,
          position: Offset(700, 400),
          timeStamp: Duration(microseconds: 100000),
          pressure: .3,
        ),
      );
      await tester.sendEventToBinding(
        const PointerMoveEvent(
          pointer: 1,
          device: 101,
          kind: PointerDeviceKind.stylus,
          position: Offset(720, 400),
          timeStamp: Duration(microseconds: 110000),
          pressure: .4,
        ),
      );
      await tester.sendEventToBinding(
        const PointerUpEvent(
          pointer: 1,
          device: 101,
          kind: PointerDeviceKind.stylus,
          position: Offset(740, 400),
          timeStamp: Duration(microseconds: 120000),
        ),
      );
      await tester.pump();
      final cs = tester.state<NoteCanvasState>(find.byType(NoteCanvas));
      expect(cs.hasPendingPencilInput, isTrue);
      var closed = false;
      switch (command) {
        case 'tool':
          state.setPencil(InputTool.eraser);
        case 'shape':
          state.addShape(ShapeKind.rectangle);
        case 'brush':
          unawaited(
            state.changeBrush(const BrushPreset(width: 7)) as Future<void>,
          );
        case 'settings':
          unawaited(state.openSettings() as Future<void>);
        case 'page-next':
          await tester.tap(find.byTooltip('笔记与页面'));
        case 'undo':
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        case 'background':
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
          addTearDown(
            () => tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.resumed,
            ),
          );
        case 'close-guard':
          unawaited(appCloseGuards.prepareToClose().then((_) => closed = true));
      }
      await tester.pump();
      expect(canvas.editor.notebook.pages.first.objects, isEmpty);
      expect(canvas.editor.pageIndex, 0);
      expect(closed, isFalse);
      if (command == 'settings') {
        expect(
          find.byKey(const ValueKey('editor-settings-panel')),
          findsNothing,
        );
      }
      if (command == 'page-next') {
        expect(find.byKey(const ValueKey('page-jump-next')), findsNothing);
      }
      gate.complete({
        'status': 'ok',
        'epoch': 1,
        'token': 1,
        'downMicros': 100000,
        'endMicros': 120000,
        'terminal': 'ended',
        'sampleCount': 5,
        'estimatedPropertiesPresent': false,
        'samples': Float64List.fromList([
          for (var i = 0; i < 5; i++) ...[
            (700.0 + i * 10) * 2,
            (i.isOdd ? 420.0 : 400.0) * 2,
            100000.0 + i * 5000,
            .3 + i * .1,
            .2,
            .3,
          ],
        ]),
      });
      await tester.pump();
      await tester.pumpAndSettle();
      await cs.settleInput();
      await repo.flush();
      await tester.pump();
      final first = canvas.editor.notebook.pages.first.objects;
      if (command == 'undo') {
        expect(first, isEmpty);
        expect(canvas.editor.canRedo, isTrue);
      } else {
        expect(
          first.where((o) => o.type == ObjectType.ink).single.points.length,
          5,
        );
      }
      if (command == 'background') {
        final saved = repo.notebook(note.id)!.pages.first.objects.single;
        expect(saved.points.length, 5);
        expect(saved.points[1].pressure, closeTo(.4, 1e-8));
      }
      if (command == 'settings') {
        expect(
          find.byKey(const ValueKey('editor-settings-panel')),
          findsOneWidget,
        );
      }
      if (command == 'tool') {
        expect(canvas.coordinator.pencilTool, InputTool.eraser);
      }
      if (command == 'shape') {
        expect(first.where((o) => o.type == ObjectType.shape).length, 1);
      }
      if (command == 'page-next') {
        await tester.tap(find.byKey(const ValueKey('page-jump-next')));
        await tester.pumpAndSettle();
        expect(canvas.editor.pageIndex, 1);
        expect(canvas.editor.notebook.pages[1].objects, isEmpty);
      }
      if (command == 'close-guard') expect(closed, isTrue);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    });
  }
}
