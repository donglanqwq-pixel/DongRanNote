import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/ui/page_jump_control.dart';

const _input = ValueKey('page-jump-input');
const _previous = ValueKey('page-jump-previous');
const _next = ValueKey('page-jump-next');

Future<void> _pumpControl(
  WidgetTester tester, {
  int page = 3,
  int count = 12,
  double width = 320,
  double scale = 1,
  Size screenSize = const Size(800, 600),
  Brightness brightness = Brightness.light,
  ValueChanged<int>? onJump,
  List<int>? pageNumbers,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(brightness: brightness),
      home: Scaffold(
        body: MediaQuery(
          data: MediaQueryData(
            size: screenSize,
            textScaler: TextScaler.linear(scale),
          ),
          child: Center(
            child: SizedBox(
              width: width,
              child: PageJumpControl(
                page: page,
                count: count,
                onJump: onJump ?? (_) {},
                pageNumbers: pageNumbers,
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

IconButton _button(WidgetTester tester, Key key) => tester.widget<IconButton>(
  find.descendant(of: find.byKey(key), matching: find.byType(IconButton)),
);

TextField _field(WidgetTester tester) =>
    tester.widget<TextField>(find.byKey(_input));

void main() {
  testWidgets('filtered navigation keeps physical page numbers', (
    tester,
  ) async {
    final jumps = <int>[];
    await _pumpControl(
      tester,
      page: 3,
      count: 7,
      pageNumbers: [1, 3, 7],
      onJump: jumps.add,
    );
    expect(find.text('/ 7'), findsOneWidget);
    await tester.tap(find.byKey(_previous));
    await tester.tap(find.byKey(_next));
    await tester.enterText(find.byKey(_input), '2');
    await tester.testTextInput.receiveAction(TextInputAction.go);
    await tester.enterText(find.byKey(_input), '7');
    await tester.testTextInput.receiveAction(TextInputAction.go);
    expect(jumps, [1, 7, 7]);

    await _pumpControl(tester, page: 7, count: 7, pageNumbers: [1, 3, 7]);
    expect(_button(tester, _next).onPressed, isNull);
    expect(_field(tester).controller!.text, '7');
  });

  testWidgets('current blank sheet can navigate to nearest visible pages', (
    tester,
  ) async {
    final jumps = <int>[];
    await _pumpControl(
      tester,
      page: 4,
      count: 7,
      pageNumbers: [1, 7],
      onJump: jumps.add,
    );
    expect(_field(tester).controller!.text, isEmpty);
    await tester.enterText(find.byKey(_input), '4');
    await tester.testTextInput.receiveAction(TextInputAction.go);
    expect(_field(tester).controller!.text, isEmpty);
    await tester.tap(find.byKey(_previous));
    await tester.tap(find.byKey(_next));
    expect(jumps, [1, 7]);
    await _pumpControl(tester, page: 4, count: 7, pageNumbers: [1, 4, 7]);
    expect(_field(tester).controller!.text, '4');
  });

  testWidgets('page row is compact and left aligned independently of total', (
    tester,
  ) async {
    for (final count in [12, 12345]) {
      await _pumpControl(tester, count: count);
      final bounds = tester.getRect(find.byType(PageJumpControl));
      final previous = tester.getRect(find.byKey(_previous));
      final input = tester.getRect(find.byKey(_input));
      final total = tester.getRect(find.text('/ $count'));
      final next = tester.getRect(find.byKey(_next));
      expect(previous.left, bounds.left);
      expect(previous.size, const Size(44, 44));
      expect(next.size, const Size(44, 44));
      expect(previous.right, lessThanOrEqualTo(input.left));
      expect(input.right, lessThanOrEqualTo(total.left));
      expect(
        tester
            .getRect(find.byKey(const ValueKey('page-jump-number-viewport')))
            .right,
        lessThanOrEqualTo(next.left),
      );
      expect(next.right, lessThanOrEqualTo(bounds.right));
      expect(input.center.dx, lessThan(bounds.center.dx));
      expect(previous.center.dy, closeTo(input.center.dy, .01));
      expect(next.center.dy, closeTo(input.center.dy, .01));
      expect(find.byTooltip('上一页'), findsOneWidget);
      expect(find.byTooltip('下一页'), findsOneWidget);
      expect(_field(tester).textAlign, TextAlign.center);
      expect(tester.takeException(), isNull);
    }
  });

  for (final size in [const Size(320, 844), const Size(390, 844)]) {
    for (final brightness in Brightness.values) {
      testWidgets('phone page jump uses 44 targets at $size $brightness', (
        tester,
      ) async {
        await _pumpControl(
          tester,
          screenSize: size,
          width: 264,
          scale: 1.6,
          brightness: brightness,
        );
        final bounds = tester.getRect(find.byType(PageJumpControl));
        expect(tester.getSize(find.byKey(_previous)), const Size(44, 44));
        expect(tester.getSize(find.byKey(_next)), const Size(44, 44));
        expect(
          tester.getCenter(find.byKey(_input)).dx,
          lessThan(bounds.center.dx),
        );
        expect(
          _field(tester).decoration!.contentPadding,
          const EdgeInsets.symmetric(vertical: 8),
        );
        expect(_field(tester).style!.fontSize, 16);
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('compact page row keeps ordered controls at phone width', (
    tester,
  ) async {
    await _pumpControl(
      tester,
      width: 220,
      screenSize: const Size(320, 844),
      scale: 1.6,
    );
    final bounds = tester.getRect(find.byType(PageJumpControl));
    final previous = tester.getRect(find.byKey(_previous));
    final input = tester.getRect(find.byKey(_input));
    final total = tester.getRect(find.text('/ 12'));
    final next = tester.getRect(find.byKey(_next));
    expect(previous.left, bounds.left);
    expect(previous.size, const Size(44, 44));
    expect(previous.right, lessThanOrEqualTo(input.left));
    expect(input.right, lessThanOrEqualTo(total.left));
    expect(
      tester
          .getRect(find.byKey(const ValueKey('page-jump-number-viewport')))
          .right,
      lessThanOrEqualTo(next.left),
    );
    expect(next.right, lessThanOrEqualTo(bounds.right));
    expect(input.center.dx, lessThan(bounds.center.dx));
    expect(tester.takeException(), isNull);
  });

  for (final clipped in [false, true]) {
    testWidgets(
      'arrow highlights leave a gap beside page numbers, clipped=$clipped',
      (tester) async {
        final jumps = <int>[];
        await _pumpControl(
          tester,
          width: clipped ? 158 : 264,
          count: 9999,
          scale: 1.6,
          onJump: jumps.add,
        );
        final input = tester.getRect(find.byKey(_input));
        final total = tester.getRect(find.text('/ 9999'));
        expect(total.center.dy, closeTo(input.center.dy, .01));
        final viewport = find.byKey(
          const ValueKey('page-jump-number-viewport'),
        );
        if (clipped) {
          expect(total.right, greaterThan(tester.getRect(viewport).right));
          final right = tester.getRect(viewport).right;
          await tester.dragFrom(
            Offset(right - 3, total.center.dy),
            const Offset(-480, 0),
          );
          await tester.pumpAndSettle();
          expect(
            tester.getRect(find.text('/ 9999')).right,
            closeTo(right, .01),
          );
        }
        for (final key in [_previous, _next]) {
          final hit = tester.getRect(find.byKey(key));
          final highlight = tester.getRect(
            find
                .descendant(
                  of: find.byKey(key),
                  matching: find.byType(Material),
                )
                .last,
          );
          expect(hit.size, const Size.square(44));
          expect(highlight.size, const Size.square(32));
          expect(highlight.center, hit.center);
          final neighbors = tester.getRect(viewport).expandToInclude(input);
          expect(
            key == _previous
                ? neighbors.left - highlight.right
                : highlight.left - neighbors.right,
            greaterThanOrEqualTo(5.99),
          );
          // The area outside the painted circle still responds to a tap.
          await tester.tapAt(hit.topLeft + const Offset(2, 2));
          await tester.pump();
        }
        expect(jumps, [2, 4]);
      },
    );
  }

  testWidgets('endpoints disable the appropriate actual-page action', (
    tester,
  ) async {
    final jumps = <int>[];
    await _pumpControl(tester, page: 1, onJump: jumps.add);
    expect(_button(tester, _previous).onPressed, isNull);
    expect(_button(tester, _next).onPressed, isNotNull);
    await tester.tap(find.byKey(_previous));
    expect(jumps, isEmpty);

    await _pumpControl(tester, page: 12, onJump: jumps.add);
    expect(_button(tester, _previous).onPressed, isNotNull);
    expect(_button(tester, _next).onPressed, isNull);
    await tester.tap(find.byKey(_next));
    expect(jumps, isEmpty);

    await _pumpControl(tester, page: 1, count: 1);
    expect(_button(tester, _previous).onPressed, isNull);
    expect(_button(tester, _next).onPressed, isNull);
  });

  testWidgets(
    'Go submits valid page directly and synchronizes before callback',
    (tester) async {
      final jumps = <int>[];
      await _pumpControl(
        tester,
        onJump: (page) {
          expect(_field(tester).controller!.text, '$page');
          jumps.add(page);
        },
      );
      expect(_field(tester).textInputAction, TextInputAction.go);
      for (final text in ['1', '12', '007']) {
        await tester.enterText(find.byKey(_input), text);
        await tester.testTextInput.receiveAction(TextInputAction.go);
        await tester.pump();
        expect(_field(tester).focusNode!.hasFocus, isFalse);
      }
      expect(jumps, [1, 12, 7]);
    },
  );

  testWidgets('invalid and out-of-range drafts do not submit', (tester) async {
    final jumps = <int>[];
    await _pumpControl(tester, onJump: jumps.add);
    for (final text in ['', '0', '-1', '13', '1.5', 'abc']) {
      await tester.enterText(find.byKey(_input), text);
      await tester.testTextInput.receiveAction(TextInputAction.go);
      await tester.pump();
    }
    expect(jumps, isEmpty);
  });

  testWidgets('arrow actions ignore drafts and synchronize before callback', (
    tester,
  ) async {
    final jumps = <int>[];
    await _pumpControl(
      tester,
      onJump: (page) {
        expect(_field(tester).controller!.text, '$page');
        jumps.add(page);
      },
    );
    await tester.enterText(find.byKey(_input), '10');
    await tester.tap(find.byKey(_next));
    await tester.pump();
    expect(_field(tester).focusNode!.hasFocus, isFalse);
    await tester.enterText(find.byKey(_input), 'invalid');
    await tester.tap(find.byKey(_previous));
    await tester.pump();
    expect(_field(tester).focusNode!.hasFocus, isFalse);
    expect(jumps, [4, 2]);
  });

  testWidgets('parent page updates replace a focused unsubmitted draft', (
    tester,
  ) async {
    await _pumpControl(tester);
    await tester.enterText(find.byKey(_input), '10');
    expect(_field(tester).focusNode!.hasFocus, isTrue);
    await _pumpControl(tester, page: 5);
    expect(_field(tester).controller!.text, '5');
    expect(_field(tester).focusNode!.hasFocus, isTrue);
  });

  for (final brightness in Brightness.values) {
    for (final scale in [1.6, 2.0]) {
      testWidgets(
        'narrow $brightness at $scale keeps left-aligned full-size actions',
        (tester) async {
          await _pumpControl(
            tester,
            page: 123,
            count: 9999,
            width: 240,
            scale: scale,
            brightness: brightness,
          );
          final bounds = tester.getRect(find.byType(PageJumpControl));
          final input = tester.getRect(find.byKey(_input));
          final total = tester.getRect(find.text('/ 9999'));
          final previous = tester.getRect(find.byKey(_previous));
          final next = tester.getRect(find.byKey(_next));
          expect(input.center.dx, lessThan(bounds.center.dx));
          expect(previous.center.dy, closeTo(input.center.dy, .01));
          expect(next.center.dy, closeTo(input.center.dy, .01));
          expect(previous.size, const Size(44, 44));
          expect(next.size, const Size(44, 44));
          expect(previous.right, lessThanOrEqualTo(input.left));
          expect(input.right, lessThanOrEqualTo(next.left));
          expect(total.center.dy, closeTo(input.center.dy, .01));
          expect(
            tester
                .getRect(
                  find.byKey(const ValueKey('page-jump-number-viewport')),
                )
                .right,
            lessThanOrEqualTo(next.left),
          );
          expect(total.left, lessThan(bounds.right));
          expect(_field(tester).style!.fontSize, 16);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
}
