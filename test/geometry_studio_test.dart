import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/geometry_studio.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/note_text_layout.dart';
import 'package:lightweight_notes/ui/geometry_studio.dart';

import 'support/font_fixtures.dart';
import 'support/test_frame.dart';
import 'support/test_view.dart';

const _capture = bool.fromEnvironment('PAPER_WORKSPACE_CAPTURE');

void main() {
  test('parabola formulas use signed terms and omit zero terms', () {
    expect(geometryParabolaFormula(.6, 0, -1), 'y = 0.6x² − 1');
    expect(geometryParabolaFormula(1, -2, 3), 'y = (x + 2)² + 3');
    expect(geometryParabolaFormula(-1, 2, 0), 'y = −(x − 2)²');
    expect(geometryParabolaFormula(0, -2, -3), 'y = −3');
    expect(geometryParabolaFormula(0, 0, 0), 'y = 0');
    expect(geometryParabolaFormula(2, 0, 0), 'y = 2x²');
  });

  test('triangle labels sit outward and formula precedes axis labels', () {
    final state = GeometryStudioState();
    final labels = state.diagram().labels;
    expect(labels[2].position.dy, greaterThan(state.triangle[2].dy));
    expect(labels[2].anchor, const Offset(.5, 1));
    expect(labels[0].position.dy, lessThan(state.triangle[0].dy));
    for (final object in state.diagram().objects(const Size(600, 800))) {
      if (object.type != ObjectType.text) continue;
      final text = layoutNoteText(object);
      expect(text.height, lessThanOrEqualTo(object.height));
      expect(text.maxIntrinsicWidth, lessThanOrEqualTo(object.width));
      text.dispose();
    }
    state.study = GeometryStudy.parabola;
    expect(state.diagram().labels.first.text, 'y = 0.6x² − 1');
    expect(state.diagram().labels.first.heading, isTrue);
  });
  group('bounded mathematical expressions', () {
    final examples = <String, double>{
      '2+3*4': 14,
      '(2+3)*4': 20,
      '-2^2': -4,
      '2^-2': .25,
      '2^3^2': 512,
      'sin(pi/2)+cos(0)': 2,
      'sqrt(9)+abs(-2)+ln(e)': 6,
      '1e-3 + .5': .501,
      'x^2 - 2*x + 1': 4,
      '2×3−4÷2': 4,
    };
    for (final entry in examples.entries) {
      test(entry.key, () {
        expect(GeometryExpression(entry.key).at(3), closeTo(entry.value, 1e-9));
      });
    }
    for (final source in [
      '',
      'x+(',
      '2x',
      'sin x',
      'alert(1)',
      'x;1',
      'sqrt()',
      '1e999',
    ]) {
      test('rejects $source', () {
        expect(() => GeometryExpression(source), throwsFormatException);
      });
    }
    test('limits expression size and recursive depth', () {
      expect(() => GeometryExpression('x' * 257), throwsFormatException);
      expect(
        () => GeometryExpression('${'(' * 60}x${')' * 60}'),
        throwsFormatException,
      );
    });
    test('undefined arithmetic leaves gaps', () {
      expect(GeometryExpression('1/x').at(0).isNaN, isTrue);
      expect(GeometryExpression('sqrt(x)').at(-1).isNaN, isTrue);
      final traces = geometryFunctionPlot(GeometryExpression('1/x').at);
      expect(traces.length, 2);
      for (final trace in traces) {
        expect(
          trace.every((p) => p.dx < 0) || trace.every((p) => p.dx > 0),
          isTrue,
        );
      }
    });
    test('off-sample pole has no artificial vertical bridge', () {
      final traces = geometryFunctionPlot(GeometryExpression('1/(x-0.123)').at);
      expect(traces.length, greaterThanOrEqualTo(2));
      for (final trace in traces) {
        expect(
          trace.every((p) => p.dx < .123) || trace.every((p) => p.dx > .123),
          isTrue,
        );
        for (final point in trace) {
          expect(point.dx, inInclusiveRange(-5, 5));
          expect(point.dy, inInclusiveRange(-4.000001, 4.000001));
        }
      }
    });
    test('steep but continuous line is clipped rather than discarded', () {
      final traces = geometryFunctionPlot((x) => 1000 * x);
      expect(traces, isNotEmpty);
      expect(traces.expand((t) => t).any((p) => p.dy.abs() >= 3.99), isTrue);
    });
  });

  test('triangle angles sum to 180 and coincident vertices are explicit', () {
    final angles = geometryTriangleAngles([
      Offset.zero,
      const Offset(3, 0),
      const Offset(0, 4),
    ]);
    expect(angles.first, closeTo(90, 1e-8));
    expect(angles.reduce((a, b) => a + b), closeTo(180, 1e-8));
    expect(
      geometryTriangleAngles([Offset.zero, Offset.zero, const Offset(1, 1)])
          .first
          .isNaN,
      isTrue,
    );
  });

  test('circle secant, tangent, missed and collapsed line', () {
    final secant = geometryLineCircle(const Offset(-4, 0), const Offset(4, 0));
    expect(secant.length, 2);
    expect(secant.first.dx, closeTo(-2.4, 1e-9));
    expect(
      geometryLineCircle(const Offset(-4, 2.4), const Offset(4, 2.4)).length,
      1,
    );
    expect(
      geometryLineCircle(const Offset(-4, 3), const Offset(4, 3)),
      isEmpty,
    );
    expect(geometryLineCircle(Offset.zero, Offset.zero), isEmpty);
    final vertical = geometryLineCircle(
      const Offset(0, -3),
      const Offset(0, 3),
    );
    expect(vertical.length, 2);
    expect(vertical.first.dy, closeTo(-2.4, 1e-9));
  });

  test('all studies export independent, grouped, editable native objects', () {
    final state = GeometryStudioState();
    for (final study in GeometryStudy.values) {
      state.study = study;
      final diagram = state.diagram();
      for (final extent in [const Size(600, 800), const Size(120, 80)]) {
        final objects = diagram.objects(extent);
        expect(objects, isNotEmpty);
        expect(objects.map((o) => o.groupId).toSet().length, 1);
        expect(objects.first.groupId, isNotNull);
        for (final object in objects) {
          expect(object.type, anyOf(ObjectType.ink, ObjectType.text));
          expect(object.locked, isFalse);
          expect(object.position.dx, greaterThanOrEqualTo(0));
          expect(object.position.dy, greaterThanOrEqualTo(0));
          expect(
            object.position.dx + object.width,
            lessThanOrEqualTo(extent.width),
          );
          expect(
            object.position.dy + object.height,
            lessThanOrEqualTo(extent.height),
          );
          final restored = NoteObject.fromJson(object.toJson());
          expect(restored.toJson(), object.toJson());
        }
        expect(
          diagram.objects(extent).first.groupId,
          isNot(objects.first.groupId),
        );
      }
    }
    expect(() => state.diagram().objects(Size.zero), throwsArgumentError);
    expect(
      () => state.diagram().objects(const Size(double.infinity, 10)),
      throwsArgumentError,
    );
  });

  test('collapsed linear transform stays finite and inside the world', () {
    final state = GeometryStudioState()..study = GeometryStudy.transform;
    state.basis[0] = Offset.zero;
    state.basis[1] = Offset.zero;
    final diagram = state.diagram();
    expect(diagram.labels.any((l) => l.text == 'det = 0.00'), isTrue);
    expect(
      diagram.traces
          .expand((t) => t.points)
          .every(
            (p) =>
                p.dx.isFinite &&
                p.dy.isFinite &&
                p.dx.abs() <= 5 &&
                p.dy.abs() <= 4,
          ),
      isTrue,
    );
    state.moveHandle(0, const Offset(100, -100));
    expect(state.basis[0], const Offset(4.3, -3.3));
    expect(geometryClampHandle(const Offset(4.4, 3.4)), const Offset(4.3, 3.3));
  });

  Future<void> open(
    WidgetTester tester, {
    required Size size,
    required bool dark,
    double textScale = 1,
    GlobalKey? capture,
    required ValueChanged<List<NoteObject>?> result,
  }) async {
    tester.useView(
      size,
      textScale: textScale,
      safeArea: const FakeViewPadding(top: 24, bottom: 20),
    );
    await tester.pumpWidget(
      RepaintBoundary(
        key: capture,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: ThemeData(
            brightness: dark ? Brightness.dark : Brightness.light,
            fontFamily: 'NotoSansSC',
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async => result(
                  await showGeometryStudio(
                    context,
                    extent: const Size(600, 800),
                    background: PageBackground(
                      color: dark ? 0xff252831 : 0xfffffefa,
                    ),
                  ),
                ),
                child: const Text('打开几何'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开几何'));
    await tester.pumpAndSettle();
  }

  testWidgets('drag triangle and keyboard-adjust a vertex, then insert', (
    tester,
  ) async {
    List<NoteObject>? result;
    final capture = GlobalKey();
    await tester.runAsync(
      () => loadTestFonts([
        FixtureFont.sans,
        FixtureFont.genericSans,
        FixtureFont.lucide,
      ]),
    );
    await open(
      tester,
      size: const Size(1100, 850),
      dark: false,
      capture: capture,
      result: (v) => result = v,
    );
    final first = find.byKey(const ValueKey('geometry-handle-0'));
    final before = tester.getCenter(first);
    await tester.drag(first, const Offset(16, -12));
    await tester.pump();
    expect(tester.getCenter(first).dx - before.dx, greaterThan(5));
    final handleSemantics = find.byWidgetPredicate(
      (widget) => widget is Semantics && widget.properties.label == '顶点 A',
    );
    final semantics = tester.widget<Semantics>(handleSemantics).properties;
    final expectedIncrease = semantics.increasedValue;
    expect(expectedIncrease, isNotEmpty);
    semantics.onIncrease!();
    await tester.pump();
    expect(
      tester.widget<Semantics>(handleSemantics).properties.value,
      expectedIncrease,
    );
    final decreased = tester.widget<Semantics>(handleSemantics).properties;
    final expectedDecrease = decreased.decreasedValue;
    decreased.onDecrease!();
    await tester.pump();
    expect(
      tester.widget<Semantics>(handleSemantics).properties.value,
      expectedDecrease,
    );
    await tester.tap(first);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    if (_capture) {
      await tester.runAsync(
        () => saveTestFrame(
          capture,
          'artifacts/reports/paper-space/geometry-triangle-wide-light.jpg',
          jpegQuality: 85,
        ),
      );
    }
    await tester.tap(find.text('插入图形'));
    await tester.pumpAndSettle();
    expect(result, isNotNull);
    final text = result!
        .where((o) => o.type == ObjectType.text)
        .map((o) => o.text)
        .join();
    expect(text, contains('A'));
    expect(text, contains('°'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('function validation, slider changes, cancel and Escape', (
    tester,
  ) async {
    List<NoteObject>? result;
    var returns = 0;
    await open(
      tester,
      size: const Size(1100, 850),
      dark: false,
      result: (v) {
        result = v;
        returns++;
      },
    );
    await tester.tap(find.text('抛物线'));
    await tester.pumpAndSettle();
    await tester.tapAt(
      tester.getCenter(find.byKey(const ValueKey('geometry-parameter-a'))) +
          const Offset(30, 0),
    );
    await tester.pump();
    expect(find.text('a = 0.6'), findsNothing);
    await tester.tap(find.text('函数'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'sin(');
    await tester.pump();
    expect(
      tester
          .widget<FilledButton>(
            find.byWidgetPredicate((w) => w is FilledButton),
          )
          .onPressed,
      isNull,
    );
    await tester.enterText(find.byType(TextField), 'cos(x) + x^2/4');
    await tester.pump();
    expect(
      tester
          .widget<FilledButton>(
            find.byWidgetPredicate((w) => w is FilledButton),
          )
          .onPressed,
      isNotNull,
    );
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(result, isNull);
    expect(returns, 1);
    await tester.tap(find.text('打开几何'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('geometry-handle-2')), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(returns, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'narrow large text function keeps keyboard input and actions usable',
    (tester) async {
      await tester.runAsync(
        () => loadTestFonts([
          FixtureFont.sans,
          FixtureFont.genericSans,
          FixtureFont.lucide,
        ]),
      );
      final frame = GlobalKey();
      final results = <List<NoteObject>?>[];
      await open(
        tester,
        size: const Size(390, 900),
        dark: true,
        textScale: 1.6,
        capture: frame,
        result: results.add,
      );

      Future<void> enterWithKeyboard(String expression) async {
        final function = find.widgetWithText(ChoiceChip, '函数');
        await tester.ensureVisible(function);
        await tester.tap(function);
        await tester.pump(const Duration(milliseconds: 220));
        final input = find.byKey(const ValueKey('geometry-function-input'));
        await tester.ensureVisible(input);
        await tester.tap(input);
        // Match a real keyboard: viewPadding stays intact, while the visible
        // bottom padding is consumed by the keyboard's view inset.
        tester.view.viewInsets = const FakeViewPadding(bottom: 290);
        tester.view.padding = const FakeViewPadding(top: 24);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 110));
        expect(tester.takeException(), isNull);
        await tester.pump(const Duration(milliseconds: 110));
        await tester.enterText(input, expression);
        await tester.pump();
        // Let the focused editable reveal itself as the keyboard opens.
        // A test-driven scroll here can mask a covered input field.
        await tester.pumpAndSettle();
        final bounds = tester.getRect(input);
        expect(bounds.top, greaterThanOrEqualTo(24));
        expect(bounds.bottom, lessThanOrEqualTo(610));
        expect(input.hitTestable(), findsOneWidget);
        expect(tester.widget<TextField>(input).controller!.text, expression);
        final insert = find.byWidgetPredicate(
          (widget) => widget is FilledButton,
        );
        expect(tester.widget<FilledButton>(insert).onPressed, isNotNull);
        for (final action in [find.text('取消'), find.text('插入图形')]) {
          await tester.ensureVisible(action);
          await tester.pump(const Duration(milliseconds: 220));
          expect(action.hitTestable(), findsOneWidget);
          expect(tester.getRect(action).bottom, lessThanOrEqualTo(610));
        }
        expect(input.hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      }

      await enterWithKeyboard('sin(x) + x^2/4');
      if (_capture) {
        await tester.runAsync(
          () => saveTestFrame(
            frame,
            'artifacts/reports/paper-space/geometry-keyboard-dark.jpg',
            jpegQuality: 85,
          ),
        );
      }
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(results, [null]);
      tester.view.viewInsets = const FakeViewPadding();
      tester.view.padding = const FakeViewPadding(top: 24, bottom: 20);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 220));
      await tester.tap(find.text('打开几何'));
      await tester.pumpAndSettle();
      await enterWithKeyboard('cos(x)');
      await tester.tap(find.text('插入图形'));
      await tester.pumpAndSettle();
      expect(results, hasLength(2));
      expect(results.last, isNotNull);
      expect(
        results.last!.any((object) => object.text == 'y = cos(x)'),
        isTrue,
      );
      expect(find.text('动态几何'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  for (final dark in [false, true]) {
    testWidgets('narrow large text interactions, dark=$dark', (tester) async {
      await tester.runAsync(
        () => loadTestFonts([
          FixtureFont.sans,
          FixtureFont.genericSans,
          FixtureFont.lucide,
        ]),
      );
      final frame = GlobalKey();
      await open(
        tester,
        size: const Size(390, 900),
        dark: dark,
        textScale: 1.6,
        capture: frame,
        result: (_) {},
      );
      for (final study in GeometryStudy.values) {
        final choice = find.widgetWithText(ChoiceChip, study.label);
        await tester.ensureVisible(choice);
        await tester.tap(choice);
        await tester.pumpAndSettle();
        final plot = find.byKey(const ValueKey('geometry-plot'));
        await tester.ensureVisible(plot);
        await tester.pumpAndSettle();
        if (study == GeometryStudy.circleLine ||
            study == GeometryStudy.transform) {
          final handle = find.byKey(const ValueKey('geometry-handle-0'));
          await tester.ensureVisible(handle);
          await tester.drag(handle, const Offset(15, -12));
          await tester.pump();
        }
        if (_capture) {
          await tester.runAsync(
            () => saveTestFrame(
              frame,
              'artifacts/reports/paper-space/geometry-${study.name}-${dark ? 'dark' : 'light'}.jpg',
              jpegQuality: 85,
            ),
          );
        }
        expect(tester.takeException(), isNull);
      }
      final cancel = find.text('取消');
      await tester.ensureVisible(cancel);
      await tester.tap(cancel);
      await tester.pumpAndSettle();
      expect(find.text('动态几何'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
}
