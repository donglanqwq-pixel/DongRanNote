import 'dart:ui' show SemanticsAction, SemanticsActionEvent;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/ui/page_thumbnail_gesture.dart';
import 'package:lightweight_notes/ui/note_menu.dart';

class _Harness extends StatefulWidget {
  const _Harness({super.key});
  @override
  State<_Harness> createState() => _HarnessState();
}

class _HarnessState extends State<_Harness> {
  final scroll = ScrollController();
  final focus = FocusNode();
  final items = List.generate(10, (i) => i);
  int menus = 0, taps = 0, dragStarts = 0, reorders = 0;
  @override
  void dispose() {
    scroll.dispose();
    focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 400,
    width: 280,
    child: ReorderableListView.builder(
      scrollController: scroll,
      primary: false,
      buildDefaultDragHandles: false,
      itemCount: items.length,
      onReorderStart: (_) => dragStarts++,
      onReorderItem: (from, to) => setState(() {
        final value = items.removeAt(from);
        items.insert(to, value);
        reorders++;
      }),
      itemBuilder: (context, index) => SizedBox(
        key: ValueKey(items[index]),
        height: 170,
        child: Column(
          children: [
            Expanded(
              child: PageThumbnailGesture(
                index: index,
                onMenu: (bounds) {
                  menus++;
                  showNoteCommandMenu<String>(
                    context: context,
                    anchor: bounds,
                    entries: const [
                      PopupMenuItem(
                        value: 'action',
                        child: Text('page action'),
                      ),
                    ],
                    label: 'page menu',
                  );
                },
                child: InkWell(
                  key: ValueKey('thumb-${items[index]}'),
                  focusNode: index == 0 ? focus : null,
                  onTap: () => taps++,
                  child: const ColoredBox(
                    color: Colors.blue,
                    child: SizedBox.expand(),
                  ),
                ),
              ),
            ),
            ReorderableDragStartListener(
              index: index,
              child: const SizedBox(
                height: 44,
                width: 200,
                child: Text('title'),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

Future<_HarnessState> _open(WidgetTester tester) async {
  final key = GlobalKey<_HarnessState>();
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: _Harness(key: key),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return key.currentState!;
}

void main() {
  testWidgets(
    'stationary hold opens only after release; small jitter stays a menu',
    (tester) async {
      final h = await _open(tester);
      final down = await tester.startGesture(
        tester.getCenter(find.byKey(const ValueKey('thumb-0'))),
      );
      await tester.pump(const Duration(milliseconds: 520));
      expect(h.menus, 0);
      expect(h.dragStarts, 0);
      await down.moveBy(const Offset(8, 0));
      await tester.pump();
      expect(h.dragStarts, 0);
      await down.up();
      await tester.pumpAndSettle();
      expect(h.menus, 1);
      expect(h.taps, 0);
      expect(find.text('page action'), findsOneWidget);
    },
  );
  testWidgets('held movement starts reorder and never leaves a menu', (
    tester,
  ) async {
    final h = await _open(tester);
    final down = await tester.startGesture(
      tester.getCenter(find.byKey(const ValueKey('thumb-0'))),
    );
    await tester.pump(const Duration(milliseconds: 520));
    await down.moveBy(const Offset(0, 30));
    await tester.pump();
    expect(h.dragStarts, 1);
    await down.moveBy(const Offset(0, 280));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    await down.up();
    await tester.pumpAndSettle();
    expect(h.reorders, 1);
    expect(h.items.first, isNot(0));
    expect(h.menus, 0);
    expect(find.text('page action'), findsNothing);
  });
  testWidgets('ordinary swipe scrolls before hold instead of reordering', (
    tester,
  ) async {
    final h = await _open(tester);
    await tester.drag(
      find.byKey(const ValueKey('thumb-1')),
      const Offset(0, -140),
    );
    await tester.pumpAndSettle();
    expect(h.scroll.offset, greaterThan(0));
    expect(h.dragStarts, 0);
    expect(h.menus, 0);
  });
  testWidgets('cancel and disposal retire held timers without a menu', (
    tester,
  ) async {
    final h = await _open(tester);
    final down = await tester.startGesture(
      tester.getCenter(find.byKey(const ValueKey('thumb-0'))),
    );
    await tester.pump(const Duration(milliseconds: 520));
    await down.cancel();
    await tester.pumpAndSettle();
    expect(h.menus, 0);
    final early = await tester.startGesture(
      tester.getCenter(find.byKey(const ValueKey('thumb-0'))),
    );
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 600));
    await early.cancel();
    expect(tester.takeException(), isNull);
  });
  testWidgets('held drag can leave the viewport without a release menu', (
    tester,
  ) async {
    final h = await _open(tester);
    final down = await tester.startGesture(
      tester.getCenter(find.byKey(const ValueKey('thumb-0'))),
    );
    await tester.pump(const Duration(milliseconds: 520));
    await down.moveTo(const Offset(300, 500));
    await tester.pump();
    expect(h.dragStarts, 1);
    await down.cancel();
    await tester.pumpAndSettle();
    expect(h.menus, 0);
    expect(find.text('page action'), findsNothing);
  });
  testWidgets('semantic long press reaches the same glass menu', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final h = await _open(tester);
    final node = tester.getSemantics(find.byType(PageThumbnailGesture).first);
    tester.platformDispatcher.onSemanticsActionEvent!(
      SemanticsActionEvent(
        type: SemanticsAction.longPress,
        viewId: tester.view.viewId,
        nodeId: node.id,
      ),
    );
    await tester.pumpAndSettle();
    expect(h.menus, 1);
    expect(find.text('page action'), findsOneWidget);
    semantics.dispose();
  });
  testWidgets('keyboard context menu reaches the same glass menu', (
    tester,
  ) async {
    final h = await _open(tester);
    h.focus.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.contextMenu);
    await tester.pumpAndSettle();
    expect(h.menus, 1);
    expect(find.text('page action'), findsOneWidget);
  });

  testWidgets('desktop right-click opens the page menu without drag', (
    tester,
  ) async {
    final h = await _open(tester);
    final press = await tester.startGesture(
      tester.getCenter(find.byKey(const ValueKey('thumb-0'))),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await press.up();
    await tester.pumpAndSettle();
    expect(h.dragStarts, 0);
    expect(h.menus, 1);
    expect(find.text('page action'), findsOneWidget);
  });
}
