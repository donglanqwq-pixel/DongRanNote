import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/gesture_audit.dart';
import 'package:lightweight_notes/core/interaction.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble.dart';
import 'package:lightweight_notes/core/viewport.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

void main() {
  testWidgets('shipping classifier records intent and pipeline without changing ordinary ink', (tester) async {
    final audit = GestureAudit.instance..setEnabled(true)..clear();
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final editor = EditorController(Notebook.blank(title: 'PRIVATE-AUDIT-TITLE'));
    final media = MediaService(repo);
    final viewport = ViewportController();
    final key = GlobalKey<NoteCanvasState>();
    final coordinator = InteractionCoordinator(
      viewport: viewport, onAction: (action) => key.currentState?.handleAction(action));
    final recognizer = ScribbleEraseRecognizer.fromJson(
      File('assets/models/scribble_intent_v2.json').readAsStringSync());
    expect(recognizer.available, isTrue);
    await tester.pumpWidget(MaterialApp(home: SizedBox(width: 600, height: 500,
      child: NoteCanvas(key: key, editor: editor, media: media, viewport: viewport,
        coordinator: coordinator, brush: const BrushPreset(), settings: const {},
        recognizer: recognizer))));
    await tester.pumpAndSettle();
    audit.clear();
    final origin = key.currentState!.pageToScreen(const Offset(150, 150));
    final pen = await tester.startGesture(origin, pointer: 17, kind: PointerDeviceKind.stylus);
    await pen.moveTo(origin + const Offset(15, 20));
    await pen.moveTo(origin + const Offset(35, 25));
    await pen.up();
    await tester.pumpAndSettle();
    expect(editor.page.objects, hasLength(1));
    final exported = audit.exportBytes();
    final data = jsonDecode(utf8.decode(exported)) as Map;
    final events = data['events'] as List;
    final operations = events.where((event) => event['type'] == 'operation').toList();
    expect(operations.map((event) => event['operation']), ['scribbleIntent', 'scribblePipeline']);
    expect(operations.every((event) => event['completed'] == true), isTrue);
    expect(events.any((event) => event['type'] == 'input-boundary'), isTrue);
    expect(utf8.decode(exported), isNot(contains('PRIVATE-AUDIT-TITLE')));
    const outputPath = String.fromEnvironment('GESTURE_AUDIT_OUTPUT');
    if (outputPath.isNotEmpty) {
      final output = File(outputPath);
      expect(output.existsSync(), isFalse);
      output.writeAsBytesSync(exported);
    }
    await tester.pumpWidget(const SizedBox());
    coordinator.dispose(); viewport.dispose(); editor.dispose(); media.dispose();
    await repo.close(); audit.clear();
  });
  testWidgets(
    'captures navigation raw and applied but not stylus trajectories',
    (tester) async {
      final audit = GestureAudit.instance
        ..setEnabled(true)
        ..clear();
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final editor = EditorController(Notebook.blank(title: 'SECRET-TITLE'));
      final media = MediaService(repo);
      final viewport = ViewportController();
      final key = GlobalKey<NoteCanvasState>();
      final coordinator = InteractionCoordinator(
        viewport: viewport,
        onAction: (a) => key.currentState?.handleAction(a),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: SizedBox(
            width: 600,
            height: 500,
            child: NoteCanvas(
              key: key,
              editor: editor,
              media: media,
              viewport: viewport,
              coordinator: coordinator,
              brush: const BrushPreset(),
              settings: const {},
              recognizer: null,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final a = await tester.startGesture(const Offset(200, 200), pointer: 1);
      final b = await tester.startGesture(const Offset(300, 200), pointer: 2);
      await a.moveTo(const Offset(180, 210));
      await b.moveTo(const Offset(340, 210));
      await tester.pump(const Duration(milliseconds: 16));
      await a.up();
      await b.up();
      await tester.pumpAndSettle();
      var text = utf8.decode(audit.exportBytes());
      final events = jsonDecode(text)['events'] as List;
      expect(events.any((e) => e['type'] == 'start'), isTrue);
      expect(events.any((e) => e['type'] == 'touch'), isTrue);
      expect(events.any((e) => e['type'] == 'target'), isTrue);
      expect(events.any((e) => e['type'] == 'applied'), isTrue);
      expect(text, isNot(contains('SECRET-TITLE')));
      audit.clear();
      final pen = await tester.startGesture(
        const Offset(200, 200),
        pointer: 3,
        kind: PointerDeviceKind.stylus,
      );
      await pen.moveTo(const Offset(220, 220));
      await pen.up();
      await tester.pumpAndSettle();
      final penEvents = jsonDecode(utf8.decode(audit.exportBytes()))['events'] as List;
      expect(penEvents, isNotEmpty);
      expect(penEvents.every((e) => e['type'] == 'input-boundary'), isTrue);
      for (final event in penEvents) {
        expect(event.keys, isNot(anyElement(isIn(['x', 'y', 'points', 'path']))));
      }
      coordinator.selectFingerTool(InputTool.move);
      final pan = await tester.startGesture(const Offset(100, 100), pointer: 5);
      await pan.moveTo(const Offset(150, 150));
      await pan.up();
      await tester.pumpAndSettle();
      final panData = utf8.decode(audit.exportBytes());
      expect(panData, contains('single-navigation'));
      expect(panData, contains('applied'));
      // Reframe after pinch/pan so test actions stay on visible paper,
      // independent of the production initial-fit policy.
      viewport.fitPage(
        editor.page.size,
        tester.getSize(find.byType(NoteCanvas)),
      );
      await tester.pumpAndSettle();
      audit.clear();
      coordinator.selectPencilTool(InputTool.eraser);
      final eraseAt = key.currentState!.pageToScreen(
        editor.page.size.center(Offset.zero),
      );
      final eraser = await tester.startGesture(
        eraseAt,
        pointer: 4,
        kind: PointerDeviceKind.stylus,
      );
      await eraser.moveTo(eraseAt + const Offset(5, 5));
      await eraser.up();
      await tester.pumpAndSettle();
      text = utf8.decode(audit.exportBytes());
      expect(text, contains('partialErase'));
      expect(
        (jsonDecode(text)['events'] as List).any((e) => e['type'] == 'touch'),
        isFalse,
      );
      audit.clear();
      coordinator.selectFingerTool(InputTool.pen);
      final beforeCount = editor.page.objects.length;
      final drawAt = key.currentState!.pageToScreen(const Offset(150, 150));
      final finger = await tester.startGesture(drawAt, pointer: 6);
      await finger.moveTo(drawAt + const Offset(70, 60));
      await finger.up();
      await tester.pumpAndSettle();
      expect(editor.page.objects.length, beforeCount + 1);
      expect(
        (jsonDecode(utf8.decode(audit.exportBytes()))['events'] as List).where(
          (e) => e['type'] != 'frame' && e['type'] != 'input-boundary',
        ),
        isEmpty,
      );

      // Move actual ink, then resize it by its handle. Neither is navigation.
      coordinator.selectFingerTool(InputTool.move);
      final object = editor.page.objects.last;
      editor.selectIds([object.id]);
      coordinator.isSelectedHit = (point) =>
          key.currentState?.selectedHit(point) ?? false;
      final bounds = editor.selectionBounds!;
      final dragAt = key.currentState!.pageToScreen(bounds.center);
      final drag = await tester.startGesture(dragAt, pointer: 7);
      await drag.moveTo(dragAt + const Offset(30, 20));
      await drag.up();
      await tester.pumpAndSettle();
      expect(identical(editor.page.objects.last, object), isFalse);
      expect(
        (jsonDecode(utf8.decode(audit.exportBytes()))['events'] as List).where(
          (e) => e['type'] != 'frame' && e['type'] != 'input-boundary',
        ),
        isEmpty,
      );
      final handleAt = key.currentState!.pageToScreen(
        editor.selectionBounds!.topLeft,
      );
      final handle = await tester.startGesture(handleAt, pointer: 8);
      await handle.moveTo(handleAt - const Offset(20, 20));
      await handle.up();
      await tester.pumpAndSettle();
      expect(
        (jsonDecode(utf8.decode(audit.exportBytes()))['events'] as List).where(
          (e) => e['type'] != 'frame' && e['type'] != 'input-boundary',
        ),
        isEmpty,
      );
      await tester.pumpWidget(const SizedBox());
      coordinator.dispose();
      viewport.dispose();
      editor.dispose();
      media.dispose();
      await repo.close();
      audit.clear();
    },
  );
}
