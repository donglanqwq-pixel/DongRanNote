import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/interaction.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/input_tool_button.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

import 'support/font_fixtures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('lightweight_notes/pencil');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  for (final cancelled in [false, true]) {
    testWidgets(
      'native double tap restores the visible tool (cancelled=$cancelled)',
      (tester) async {
        if (Platform.environment.containsKey('ERASER_BUFFER_CAPTURE')) {
          tester.view.physicalSize = const Size(1100, 850);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          await tester.runAsync(() async {
            for (final font in {
              'NotoSansSC': 'assets/fonts/NotoSansSC-Regular.ttf',
              'packages/lucide_icons_flutter/Lucide':
                  'packages/lucide_icons_flutter/assets/lucide.ttf',
            }.entries) {
              await (FontLoader(
                font.key,
              )..addFont(loadFontFixture(font.value))).load();
            }
          });
        }
        final banners = <String>[];
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'showToolSwitch') {
            banners.add((call.arguments as Map)['label'] as String);
            return false;
          }
          return null;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        final note = await repo.createNotebook('temporary eraser');
        final captureKey = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: captureKey,
            child: MaterialApp(
              theme: buildNoteTheme(Brightness.light),
              home: EditorScreen(repository: repo, notebook: note),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final canvas = tester.widget<NoteCanvas>(find.byType(NoteCanvas));
        canvas.coordinator.selectPencilTool(InputTool.lasso);

        Finder pencilButton(String label) => find.byWidgetPredicate(
          (widget) => widget is InputToolButton && widget.label == label,
        );
        bool active(String label) =>
            tester.widget<InputToolButton>(pencilButton(label)).pencilSelected;

        await messenger.handlePlatformMessage(
          channel.name,
          const StandardMethodCodec().encodeMethodCall(
            const MethodCall('doubleTap'),
          ),
          (_) {},
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 240));
        expect(active('橡皮擦'), isTrue);
        expect(active('圈选'), isFalse);
        final banner = find.byKey(const ValueKey('tool-switch-notice'));
        expect(banner, findsOneWidget);

        final point =
            tester.getTopLeft(find.byType(NoteCanvas)) +
            canvas.viewport.documentToScreen(const Offset(210, 290));
        canvas.editor.addInk([
          const InkPoint(200, 290),
          const InkPoint(220, 290),
        ], const BrushPreset());
        await tester.pump();
        final gesture = await tester.startGesture(
          point,
          kind: PointerDeviceKind.stylus,
        );
        expect(canvas.editor.page.objects, isEmpty);
        if (cancelled) {
          await gesture.cancel(timeStamp: const Duration(milliseconds: 70));
        } else {
          await gesture.up(timeStamp: const Duration(milliseconds: 70));
        }
        await tester.pump();
        expect(canvas.editor.page.objects, hasLength(cancelled ? 1 : 0));
        if (!cancelled) {
          expect(active('橡皮擦'), isTrue);
          expect(active('圈选'), isFalse);
          await tester.runAsync(() => _capture(captureKey, 'lift'));
          await tester.pump(const Duration(milliseconds: 399));
          expect(active('橡皮擦'), isTrue);
          expect(banners, ['橡皮擦']);
          await tester.runAsync(() => _capture(captureKey, 'buffer-399ms'));
          await tester.pump(const Duration(milliseconds: 1));
        }
        expect(active('橡皮擦'), isFalse);
        expect(active('圈选'), isTrue);
        expect(banners, ['橡皮擦', '圈选']);
        expect(banner, findsOneWidget);
        if (!cancelled) {
          await tester.pump(const Duration(milliseconds: 240));
          await tester.runAsync(() => _capture(captureKey, 'restored'));
        }
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        await repo.close();
      },
    );
  }

  testWidgets(
    'queued double tap keeps the erase buffer before writing resumes',
    (tester) async {
      const samples = MethodChannel('lightweight_notes/pencil_samples');
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = const Size(2200, 1800);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      final firstRead = Completer<Map<String, Object>>();
      final claimed = <int>[];
      final banners = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'showToolSwitch') {
          banners.add((call.arguments as Map)['label'] as String);
          return false;
        }
        return null;
      });
      messenger.setMockMethodCallHandler(samples, (call) async {
        final args = call.arguments as Map;
        if (call.method == 'claimStroke') {
          final token = args['device'] as int;
          claimed.add(token);
          return {'status': 'ok', 'epoch': 1, 'token': token};
        }
        if (call.method == 'takeStroke') {
          final token = args['token'] as int;
          return token == 1 ? firstRead.future : _history(token);
        }
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(channel, null);
        messenger.setMockMethodCallHandler(samples, null);
      });
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final note = await repo.createNotebook('ordered temporary eraser');
      await repo.saveSettings({
        'smartErase': false,
        'shapeAssist': false,
        'eraserMode': 'whole',
      });
      await tester.pumpWidget(
        MaterialApp(
          home: EditorScreen(repository: repo, notebook: note),
        ),
      );
      await tester.pumpAndSettle();
      final canvas = tester.widget<NoteCanvas>(find.byType(NoteCanvas));
      final state = tester.state<NoteCanvasState>(find.byType(NoteCanvas));
      canvas.viewport.setTransform(scale: 1, translation: Offset.zero);
      canvas.editor.addInk([
        const InkPoint(195, 400),
        const InkPoint(205, 400),
      ], const BrushPreset());
      final eraseTarget = canvas.editor.page.objects.single.id;
      final origin = tester.getTopLeft(find.byType(NoteCanvas));
      await tester.pump();

      Future<void> down(int pointer, Offset point) => tester.sendEventToBinding(
        PointerDownEvent(
          pointer: pointer,
          device: pointer,
          kind: PointerDeviceKind.stylus,
          position: origin + point,
          timeStamp: Duration(microseconds: pointer * 100000),
        ),
      );
      Future<void> up(int pointer, Offset point) => tester.sendEventToBinding(
        PointerUpEvent(
          pointer: pointer,
          device: pointer,
          kind: PointerDeviceKind.stylus,
          position: origin + point,
          timeStamp: Duration(microseconds: pointer * 100000 + 20000),
        ),
      );
      const first = Offset(200, 200);
      const second = Offset(200, 300);
      const scratch = Offset(200, 400);
      const resume = Offset(200, 600);
      await down(1, first);
      await up(1, first + const Offset(20, 0));
      expect(state.hasPendingPencilInput, isTrue);
      await down(2, second);
      await messenger.handlePlatformMessage(
        channel.name,
        const StandardMethodCodec().encodeMethodCall(
          const MethodCall('doubleTap'),
        ),
        (_) {},
      );
      await tester.pump();
      await up(2, second + const Offset(20, 0));
      await down(3, scratch);
      await up(3, scratch);
      // A second erase starts within the buffer even while the ordered events
      // are still waiting for the first stroke's native samples.
      await down(4, scratch);
      await up(4, scratch);
      firstRead.complete(_history(1));
      for (var i = 0; i < 20 && state.hasPendingPencilInput; i++) {
        await tester.pump();
      }
      expect(state.hasPendingPencilInput, isFalse);
      expect(claimed, [1, 2]);
      expect(canvas.editor.page.objects, hasLength(2));
      expect(
        canvas.editor.page.objects.map((object) => object.id),
        isNot(contains(eraseTarget)),
      );
      expect(canvas.coordinator.pencilTool, InputTool.eraser);
      await tester.pump(const Duration(milliseconds: 399));
      expect(canvas.coordinator.pencilTool, InputTool.eraser);
      await tester.pump(const Duration(milliseconds: 1));
      expect(canvas.coordinator.pencilTool, InputTool.pen);
      await down(5, resume);
      await up(5, resume + const Offset(20, 0));
      await tester.pumpAndSettle();
      expect(claimed, [1, 2, 5]);
      expect(canvas.editor.page.objects, hasLength(3));
      expect(
        tester
            .widget<InputToolButton>(
              find.byWidgetPredicate(
                (widget) => widget is InputToolButton && widget.label == '书写笔',
              ),
            )
            .pencilSelected,
        isTrue,
      );
      expect(banners, ['橡皮擦', '书写笔']);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await repo.close();
    },
  );

  testWidgets('tapping the temporary eraser makes it the Pencil tool', (
    tester,
  ) async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final note = await repo.createNotebook('eraser tool override');
    await tester.pumpWidget(
      MaterialApp(
        theme: buildNoteTheme(Brightness.light),
        home: EditorScreen(repository: repo, notebook: note),
      ),
    );
    await tester.pumpAndSettle();
    final canvas = tester.widget<NoteCanvas>(find.byType(NoteCanvas));
    final input = canvas.coordinator;
    input.selectPencilTool(InputTool.lasso);
    final fingerTool = input.fingerTool;
    input.pencilDoubleTap();
    await tester.pumpAndSettle();
    final button = find.byWidgetPredicate(
      (widget) => widget is InputToolButton && widget.label == '橡皮擦',
    );
    expect(tester.widget<InputToolButton>(button).pencilSelected, isTrue);
    await tester.tap(button, kind: PointerDeviceKind.stylus);
    await tester.pumpAndSettle();
    expect(input.temporaryEraser.isTemporary, isFalse);
    expect(input.fingerTool, fingerTool);
    final position =
        tester.getTopLeft(find.byType(NoteCanvas)) +
        canvas.viewport.documentToScreen(const Offset(210, 290));
    final erasing = await tester.startGesture(
      position,
      kind: PointerDeviceKind.stylus,
    );
    await erasing.up(timeStamp: const Duration(milliseconds: 70));
    expect(input.pencilTool, InputTool.eraser);
    expect(tester.widget<InputToolButton>(button).pencilSelected, isTrue);
    // Another double tap still returns to the previous non-eraser tool.
    input.pencilDoubleTap();
    expect(input.pencilTool, InputTool.lasso);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    await repo.close();
  });

  for (final late in [false, true]) {
    testWidgets(
      'feedback cancels on inactive with late native response=$late',
      (tester) async {
        final show = Completer<bool>();
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'capabilities') return <String, Object>{};
          if (call.method == 'showToolSwitch') {
            return late ? show.future : false;
          }
          return null;
        });
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        final note = await repo.createNotebook('isolated banner review');
        addTearDown(() {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          messenger.setMockMethodCallHandler(channel, null);
        });
        await tester.pumpWidget(
          MaterialApp(
            theme: buildNoteTheme(Brightness.light),
            home: EditorScreen(repository: repo, notebook: note),
          ),
        );
        await tester.pumpAndSettle();
        final coordinator = tester
            .widget<NoteCanvas>(find.byType(NoteCanvas))
            .coordinator;
        coordinator.selectPencilTool(InputTool.lasso);
        coordinator.pencilDoubleTap();
        await tester.pump();
        if (!late) {
          await tester.pump(const Duration(milliseconds: 240));
          expect(
            find.byKey(const ValueKey('tool-switch-notice')),
            findsOneWidget,
          );
        }
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        if (late) show.complete(false);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 240));
        final observedCount = find
            .byKey(const ValueKey('tool-switch-notice'))
            .evaluate()
            .length;
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        await repo.close();
        expect(
          observedCount,
          0,
          reason:
              'Feedback must cancel at inactive, including in-flight responses',
        );
      },
    );
  }
}

Future<void> _capture(GlobalKey key, String name) async {
  final directory = Platform.environment['ERASER_BUFFER_CAPTURE'];
  if (directory == null) return;
  final boundary =
      key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final image = await boundary.toImage();
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    await File('$directory/$name.png').writeAsBytes(
      data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
    );
  } finally {
    image.dispose();
  }
}

Map<String, Object> _history(int token) => {
  'status': 'ok',
  'epoch': 1,
  'token': token,
  'downMicros': token * 100000,
  'endMicros': token * 100000 + 20000,
  'terminal': 'ended',
  'sampleCount': 2,
  'estimatedPropertiesPresent': false,
  'samples': Float64List.fromList([
    400,
    (token + 1) * 200,
    token * 100000,
    .5,
    0,
    0,
    440,
    (token + 1) * 200,
    token * 100000 + 20000,
    .5,
    0,
    0,
  ]),
};
