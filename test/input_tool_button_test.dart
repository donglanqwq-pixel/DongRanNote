import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:lightweight_notes/ui/input_tool_button.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:lightweight_notes/core/interaction.dart';
import 'package:lightweight_notes/ui/toolbar_metrics.dart';

void main() {
  testWidgets(
    'active property cap and button circle keep the same radius while held',
    (tester) async {
      var active = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, update) => InputToolButton(
                icon: LucideIcons.penLine,
                label: 'pen',
                fingerSelected: false,
                pencilSelected: true,
                propertiesActive: active,
                onSelected: (_) {},
                onLongPress: () => update(() => active = true),
              ),
            ),
          ),
        ),
      );
      final pen = find.byType(InputToolButton);
      final pointer = await tester.startGesture(tester.getCenter(pen));
      await tester.pump(const Duration(milliseconds: 260));
      await tester.pump();
      final scale = tester.widget<AnimatedScale>(
        find.descendant(of: pen, matching: find.byType(AnimatedScale)),
      );
      expect(active, isTrue);
      expect(scale.scale, 1);
      expect(scale.duration, Duration.zero);
      final button = tester.widget<IconButton>(
        find.descendant(of: pen, matching: find.byType(IconButton)),
      );
      expect(
        button.style!.maximumSize!.resolve({}),
        const Size.square(toolbarHighlightDiameter),
      );
      await pointer.up();
    },
  );
  testWidgets(
    'touch pen mouse and cancellation do not share selection origin',
    (tester) async {
      final choices = <ui.PointerDeviceKind>[];
      var holds = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: InputToolButton(
              icon: Icons.edit,
              label: 'tool',
              fingerSelected: false,
              pencilSelected: false,
              onSelected: choices.add,
              onLongPress: () => holds++,
            ),
          ),
        ),
      );
      final target = find.byTooltip('tool');
      await tester.tap(target, kind: ui.PointerDeviceKind.touch);
      await tester.pump();
      await tester.tap(target, kind: ui.PointerDeviceKind.stylus);
      await tester.pump();
      await tester.tap(target, kind: ui.PointerDeviceKind.mouse);
      await tester.pump();
      expect(choices, [
        ui.PointerDeviceKind.touch,
        ui.PointerDeviceKind.stylus,
        ui.PointerDeviceKind.mouse,
      ]);
      await tester.longPress(target, kind: ui.PointerDeviceKind.touch);
      await tester.pump();
      expect(holds, 1);
      expect(choices.length, 3);
      final g = await tester.startGesture(tester.getCenter(target));
      await g.cancel();
      await tester.pump();
      final a = await tester.startGesture(
        tester.getCenter(target),
        pointer: 101,
        kind: ui.PointerDeviceKind.stylus,
      );
      final b = await tester.startGesture(
        tester.getCenter(target),
        pointer: 102,
        kind: ui.PointerDeviceKind.touch,
      );
      await a.up();
      await b.cancel();
      await tester.pump();
      expect(choices.length, 3);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(choices.last, ui.PointerDeviceKind.mouse);
    },
  );
  testWidgets(
    'editor keeps touch and pencil assignments independently across reopen',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 850);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = MemoryKeyValueStore();
      final repo = await LibraryRepository.open(store: store);
      await repo.createNotebook('双输入');
      await tester.pumpWidget(NotesApp(repository: repo));
      await tester.pumpAndSettle();
      await tester.tap(find.text('双输入'));
      await tester.pumpAndSettle();
      final canvas = tester.widget<NoteCanvas>(find.byType(NoteCanvas));
      Future<void> pick(String name, ui.PointerDeviceKind kind) async {
        await tester.ensureVisible(find.byTooltip(name));
        await tester.tap(find.byTooltip(name), kind: kind);
        await tester.pumpAndSettle();
      }

      await pick('橡皮擦', ui.PointerDeviceKind.touch);
      expect(canvas.coordinator.fingerTool, InputTool.eraser);
      expect(canvas.coordinator.pencilTool, InputTool.pen);
      await pick('圈选', ui.PointerDeviceKind.stylus);
      expect(canvas.coordinator.fingerTool, InputTool.eraser);
      expect(canvas.coordinator.pencilTool, InputTool.lasso);
      await pick('移动', ui.PointerDeviceKind.touch);
      expect(canvas.coordinator.fingerTool, InputTool.move);
      expect(canvas.coordinator.pencilTool, InputTool.lasso);
      await pick('书写笔', ui.PointerDeviceKind.mouse);
      expect(canvas.coordinator.fingerTool, InputTool.move);
      expect(canvas.coordinator.pencilTool, InputTool.pen);
      await tester.longPress(
        find.byTooltip('橡皮擦'),
        kind: ui.PointerDeviceKind.stylus,
      );
      await tester.pumpAndSettle();
      expect(canvas.coordinator.fingerTool, InputTool.move);
      expect(canvas.coordinator.pencilTool, InputTool.pen);
      await tester.pump(const Duration(milliseconds: 220));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await repo.close();
      final reopened = await LibraryRepository.open(store: store);
      expect(reopened.settings['fingerTool'], 'move');
      expect(reopened.settings['pencilTool'], 'pen');
      await reopened.close();
    },
  );
}
