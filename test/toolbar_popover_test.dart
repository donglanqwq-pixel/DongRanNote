import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/ui/note_dialog.dart';
import 'package:lightweight_notes/ui/note_dialog_route.dart';
import 'package:lightweight_notes/ui/note_menu.dart';
import 'package:lightweight_notes/ui/toolbar_popover.dart';

const _anchor = Rect.fromLTWH(180, 100, 44, 44);
const _toolbar = Rect.fromLTWH(80, 94, 400, 56);

Future<void> _host(
  WidgetTester tester, {
  Rect anchor = _anchor,
  Rect toolbar = _toolbar,
  Axis axis = Axis.horizontal,
  bool anchored = true,

  Brightness brightness = Brightness.light,
  Widget? content,
  VoidCallback? onAction,
  ValueChanged<int?>? onResult,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(brightness: brightness),
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () async {
              final result = await showNoteDialog<int>(
                context: context,
                anchor: anchored ? anchor : null,
                toolbar: toolbar,
                axis: axis,
                builder: (context) => NoteDialog(
                  key: const ValueKey('parameters'),
                  title: 'Parameters',
                  content:
                      content ??
                      const SizedBox(height: 64, child: Text('Value')),
                  actions: [
                    TextButton(
                      onPressed: () {
                        onAction?.call();
                        Navigator.of(context).pop(7);
                      },
                      child: const Text('Apply'),
                    ),
                  ],
                ),
              );
              onResult?.call(result);
            },
            child: const Text('Open'),
          ),
        ),
      ),
      builder: (context, child) =>
          MediaQuery(data: MediaQuery.of(context), child: child!),
    ),
  );
  await tester.tap(find.text('Open'));
  await tester.pump();
}

void main() {
  for (final axis in Axis.values) {
    testWidgets('toolbar bounds keep 28 gap outside six pixel padding $axis', (
      tester,
    ) async {
      final barKey = GlobalKey();
      var reads = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: axis == Axis.horizontal
                  ? Alignment.topCenter
                  : Alignment.centerRight,
              child: Padding(
                padding: const EdgeInsets.only(top: 80, right: 40),
                child: Padding(
                  key: barKey,
                  padding: const EdgeInsets.all(6),
                  child: NoteMenuButton<int>(
                    tooltip: 'Padded commands',
                    connected: true,
                    axis: axis,
                    toolbarBounds: () {
                      reads++;
                      final box =
                          barKey.currentContext!.findRenderObject()!
                              as RenderBox;
                      return box.localToGlobal(Offset.zero) & box.size;
                    },
                    itemBuilder: (_) => const [
                      PopupMenuItem(value: 1, child: Text('Padded action')),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      expect(reads, 0);
      final toolbar = tester.getRect(find.byKey(barKey));
      await tester.tap(find.byTooltip('Padded commands'));
      await tester.pumpAndSettle();
      final panel = tester.getRect(
        find.widgetWithText(TextButton, 'Padded action'),
      );
      expect(reads, 1);
      if (axis == Axis.horizontal) {
        expect(panel.top - toolbar.bottom, 28);
      } else {
        expect(toolbar.left - panel.right, 28);
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'content toolbar bounds keep 28 gap outside selection bar padding',
    (tester) async {
      final barKey = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topCenter,
              child: Padding(
                key: barKey,
                padding: const EdgeInsets.all(6),
                child: NoteContentMenuButton<int>(
                  tooltip: 'Padded content',
                  icon: const SizedBox(width: 20, height: 20),
                  toolbarBounds: () {
                    final box =
                        barKey.currentContext!.findRenderObject()! as RenderBox;
                    return box.localToGlobal(Offset.zero) & box.size;
                  },
                  onSelected: (_) {},
                  contentBuilder: (_, selected) => TextButton(
                    onPressed: () => selected(1),
                    child: const Text('Selection action'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final toolbar = tester.getRect(find.byKey(barKey));
      await tester.tap(find.byTooltip('Padded content'));
      await tester.pumpAndSettle();
      final panel = tester.getRect(find.byType(SingleChildScrollView));
      expect(panel.top - toolbar.bottom, 28);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'connected commands wrap rows, preserve keyboard and dispatch after exit',
    (tester) async {
      final values = <int>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topCenter,
              child: Padding(
                padding: const EdgeInsets.only(top: 80),
                child: NoteMenuButton<int>(
                  tooltip: 'Commands',
                  connected: true,
                  onSelected: values.add,
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 1, child: Text('First')),
                    PopupMenuItem(
                      value: 2,
                      enabled: false,
                      child: Text('Disabled'),
                    ),
                    PopupMenuItem(value: 3, child: Text('Last')),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      final source = tester.getRect(find.byType(NoteMenuButton<int>));
      await tester.tap(find.byTooltip('Commands'));
      await tester.pumpAndSettle();
      final first = tester.getRect(find.widgetWithText(TextButton, 'First'));
      expect(first.top, source.bottom + 28);
      expect(first.width, lessThan(320));
      expect(
        InheritedToolbarPopover.of(tester.element(find.text('First'))),
        isTrue,
      );
      expect(
        Focus.of(tester.element(find.text('First'))).hasPrimaryFocus,
        isTrue,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(values, [3]);
      await tester.pumpAndSettle();
      expect(values, [3]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'content commands share connected route and reject duplicate results',
    (tester) async {
      final values = <int>[];
      ValueChanged<int>? choose;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topCenter,
              child: NoteContentMenuButton<int>(
                tooltip: 'Content commands',
                icon: const SizedBox(width: 20, height: 20),
                onSelected: values.add,
                contentBuilder: (context, selected) {
                  choose = selected;
                  return TextButton(
                    onPressed: () => selected(5),
                    child: const Text('Content action'),
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byTooltip('Content commands'));
      await tester.pumpAndSettle();
      expect(
        InheritedToolbarPopover.of(tester.element(find.text('Content action'))),
        isTrue,
      );
      final action = tester.getRect(
        find.widgetWithText(TextButton, 'Content action'),
      );
      expect(action.width, lessThan(320));
      choose!(5);
      choose!(6);
      await tester.pump();
      expect(values, [5]);
      await tester.pumpAndSettle();
      expect(values, [5]);
      expect(find.text('Content action'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('horizontal toolbar panel uses 28 gap and transparent barrier', (
    tester,
  ) async {
    await _host(tester);
    await tester.pumpAndSettle();
    final rect = tester.getRect(find.byKey(const ValueKey('parameters')));
    expect(rect.top, _toolbar.bottom + 28);
    expect(rect.center.dx, _anchor.center.dx);
    expect(rect.width, 340);
    expect(find.byType(Dialog), findsNothing);
    expect(find.byType(NoteGlassSurface), findsOneWidget);
    final route = ModalRoute.of(tester.element(find.byType(NoteDialog)))!;
    expect(route.barrierColor, isNull);
    expect(route.barrierDismissible, isTrue);
    expect(
      InheritedToolbarPopover.of(tester.element(find.byType(NoteDialog))),
      isTrue,
    );
    await tester.tapAt(const Offset(790, 590));
    await tester.pumpAndSettle();
    expect(find.byType(NoteDialog), findsNothing);
  });

  testWidgets('vertical toolbar attaches on its available side', (
    tester,
  ) async {
    const toolbar = Rect.fromLTWH(680, 60, 56, 440);
    const anchor = Rect.fromLTWH(686, 180, 44, 44);
    await _host(tester, anchor: anchor, toolbar: toolbar, axis: Axis.vertical);
    await tester.pumpAndSettle();
    final rect = tester.getRect(find.byType(NoteDialog));
    expect(rect.right, toolbar.left - 28);
    expect(rect.center.dy, anchor.center.dy);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'enter and reverse disable pointer focus and semantics until exit completes',
    (tester) async {
      var actions = 0;
      var returned = false;
      await _host(
        tester,
        onAction: () => actions++,
        onResult: (_) => returned = true,
        content: const TextField(),
      );
      await tester.pump(const Duration(milliseconds: 60));
      expect(find.text('Apply').hitTestable(), findsNothing);
      final editable = tester.widget<EditableText>(find.byType(EditableText));
      expect(editable.focusNode.canRequestFocus, isFalse);
      final exclusions = tester.widgetList<ExcludeSemantics>(
        find.ancestor(
          of: find.byType(NoteDialog),
          matching: find.byType(ExcludeSemantics),
        ),
      );
      expect(exclusions.any((widget) => widget.excluding), isTrue);
      await tester.pumpAndSettle();
      expect(find.text('Apply').hitTestable(), findsOneWidget);
      expect(editable.focusNode.canRequestFocus, isTrue);
      await tester.tap(find.text('Apply'));
      await tester.pump(const Duration(milliseconds: 16));
      expect(actions, 1);
      expect(returned, isFalse);
      expect(find.text('Apply').hitTestable(), findsNothing);
      expect(editable.focusNode.canRequestFocus, isFalse);
      await tester.pumpAndSettle();
      expect(returned, isTrue);
      expect(find.byType(NoteDialog), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Escape dismisses only after the full reverse animation', (
    tester,
  ) async {
    var returned = false;
    await _host(tester, onResult: (_) => returned = true);
    await tester.pumpAndSettle();
    final route = ModalRoute.of(tester.element(find.byType(NoteDialog)))!;
    expect(route.transitionDuration, const Duration(milliseconds: 180));
    expect(route.reverseTransitionDuration, const Duration(milliseconds: 120));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    expect(find.byType(NoteDialog), findsOneWidget);
    expect(returned, isFalse);
    await tester.pumpAndSettle();
    expect(find.byType(NoteDialog), findsNothing);
    expect(returned, isTrue);
  });

  for (final brightness in Brightness.values) {
    testWidgets('safe area narrow large text keyboard $brightness', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 760);
      tester.view.devicePixelRatio = 1;
      tester.view.padding = const FakeViewPadding(top: 40, bottom: 24);
      tester.view.viewPadding = const FakeViewPadding(top: 40, bottom: 24);
      tester.view.viewInsets = const FakeViewPadding(bottom: 260);
      tester.platformDispatcher.textScaleFactorTestValue = 1.8;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await _host(
        tester,
        brightness: brightness,
        anchor: const Rect.fromLTWH(100, 60, 44, 44),
        toolbar: const Rect.fromLTWH(20, 54, 280, 56),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [for (var i = 0; i < 30; i++) Text('Parameter $i')],
        ),
      );
      await tester.pumpAndSettle();
      final rect = tester.getRect(find.byType(NoteDialog));
      expect(rect.left, greaterThanOrEqualTo(12));
      expect(rect.right, lessThanOrEqualTo(308));
      expect(rect.top, greaterThanOrEqualTo(52));
      expect(rect.bottom, lessThanOrEqualTo(488));
      expect(
        Theme.of(tester.element(find.byType(NoteDialog))).brightness,
        brightness,
      );
      await tester.drag(
        find.byType(SingleChildScrollView).first,
        const Offset(0, -2000),
      );
      await tester.pumpAndSettle();
      expect(find.text('Apply').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('unanchored NoteDialog retains modal surface and default width', (
    tester,
  ) async {
    await _host(tester, anchored: false);
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsOneWidget);
    expect(find.byType(NoteGlassSurface), findsOneWidget);
    expect(tester.getSize(find.byType(NoteGlassSurface)).width, 340);
    final route = ModalRoute.of(tester.element(find.byType(NoteDialog)))!;
    expect(route.barrierColor, Colors.black54);
    expect(
      InheritedToolbarPopover.of(tester.element(find.byType(NoteDialog))),
      isFalse,
    );
    expect(tester.takeException(), isNull);
  });

  test('shared connected path has 16 round head and 26 body corners', () {
    final path = connectedToolbarPanelPath(
      const Offset(40, 100),
      const Rect.fromLTWH(100, 50, 200, 180),
      true,
    );
    expect(path.contains(const Offset(24.1, 100)), isTrue);
    expect(path.contains(const Offset(23.9, 100)), isFalse);
    expect(path.contains(const Offset(80, 100)), isTrue);
    expect(path.contains(const Offset(101, 51)), isFalse);
    expect(path.contains(const Offset(126, 51)), isTrue);
  });
}
