import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/interaction.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/viewport.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/ui/lasso_magnifier.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

final _lens = find.byKey(const ValueKey('lasso-magnifier-lens'));

class _Harness {
  _Harness(this.repository)
    : editor = EditorController(
        Notebook(
          id: 'magnifier',
          title: 'Magnifier',
          pages: [
            NotePage(
              id: 'page',
              width: 400,
              height: 400,
              objects: [
                NoteObject(
                  id: 'shape',
                  type: ObjectType.shape,
                  position: const Offset(100, 100),
                  width: 80,
                  height: 80,
                  fillColor: 0xff253849,
                ),
              ],
            ),
          ],
        ),
        automaticBlankPages: 0,
      ),
      media = MediaService(repository) {
    coordinator = InteractionCoordinator(
      viewport: viewport,
      fingerTool: InputTool.lasso,
      pencilTool: InputTool.lasso,
      onAction: (action) => key.currentState?.handleAction(action),
      isSelectedHit: (point) => key.currentState?.selectedHit(point) ?? false,
    );
  }

  final LibraryRepository repository;
  final EditorController editor;
  final MediaService media;
  final viewport = ViewportController();
  final key = GlobalKey<NoteCanvasState>();
  late final InteractionCoordinator coordinator;
  static const origin = Offset(40, 50);

  static Future<_Harness> mount(WidgetTester tester) async {
    final h = _Harness(
      await LibraryRepository.open(store: MemoryKeyValueStore()),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.only(left: 40, top: 50),
            child: SizedBox(
              width: 600,
              height: 500,
              child: NoteCanvas(
                key: h.key,
                editor: h.editor,
                media: h.media,
                viewport: h.viewport,
                coordinator: h.coordinator,
                brush: const BrushPreset(),
                settings: const {'objectSnap': false},
                recognizer: null,
                magnifierObstacles: () => [
                  const Rect.fromLTWH(40, 50, 600, 56),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    h.viewport.setTransform(scale: 1, rotation: 0, translation: Offset.zero);
    await tester.pump();
    return h;
  }
}

void _expectFocus(WidgetTester tester, Offset globalPoint) {
  expect(_lens, findsOneWidget);
  final lens = tester.widget<LassoMagnifierLens>(_lens);
  final bounds = tester.getRect(_lens);
  expect(lens.size, const Size(156, 96));
  expect(lens.magnificationScale, 1.8);
  expect(
    (bounds.center + lens.focalPointOffset - globalPoint).distance,
    lessThan(0.001),
  );
  expect(bounds.left, greaterThanOrEqualTo(48));
  expect(bounds.top, greaterThanOrEqualTo(58));
  expect(bounds.right, lessThanOrEqualTo(632));
  expect(bounds.bottom, lessThanOrEqualTo(542));
  expect(
    bounds.overlaps(const Rect.fromLTWH(40, 50, 600, 56).inflate(8)),
    isFalse,
  );
}

double _opacity(WidgetTester tester) =>
    tester.widget<LassoMagnifierLens>(_lens).opacity;

void _testCanvas(
  String name,
  Future<void> Function(WidgetTester, _Harness) body,
) {
  testWidgets(name, (tester) async {
    final h = await _Harness.mount(tester);
    try {
      await body(tester, h);
    } finally {
      h.key.currentState?.cancel();
      await tester.pumpWidget(const SizedBox());
      h.coordinator.dispose();
      h.viewport.dispose();
      h.editor.dispose();
      h.media.dispose();
      await h.repository.close();
    }
  });
}

void main() {
  _testCanvas(
    'touch lasso tracks transformed canvas coordinates and releases',
    (tester, h) async {
      h.viewport.setTransform(
        scale: 1.2,
        rotation: 0.15,
        translation: const Offset(30, 35),
      );
      await tester.pump();
      final snapshot = h.viewport.snapshot;
      final before = h.editor.page.toJson();
      final start =
          _Harness.origin + snapshot.documentToScreen(const Offset(70, 70));
      final finger = await tester.startGesture(start);
      await tester.pump(const Duration(milliseconds: 20));
      expect(_lens, findsNothing);
      final next = start + const Offset(70, 60);
      await finger.moveTo(next, timeStamp: const Duration(milliseconds: 30));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 180));
      _expectFocus(tester, next);
      expect(_opacity(tester), 1);
      final moved = next + const Offset(60, 45);
      await finger.moveTo(moved, timeStamp: const Duration(milliseconds: 60));
      await tester.pump();
      _expectFocus(tester, moved);
      expect(h.viewport.translation, snapshot.translation);
      expect(h.viewport.scale, snapshot.scale);
      expect(h.viewport.rotation, snapshot.rotation);
      await finger.up(timeStamp: const Duration(milliseconds: 80));
      await tester.pump();
      expect(_lens, findsOneWidget);
      await tester.pump(const Duration(milliseconds: 60));
      expect(
        _opacity(tester),
        closeTo(Curves.easeInOutCubic.transform(0.5), 0.001),
      );
      await tester.pump(const Duration(milliseconds: 61));
      expect(_lens, findsNothing);
      expect(h.editor.page.toJson(), before);
      expect(h.editor.undoCount, 0);
      expect(h.editor.hasTransaction, isFalse);
    },
  );

  _testCanvas('second finger cancels active lasso and releases lens', (
    tester,
    h,
  ) async {
    final before = h.editor.page.toJson();
    final first = await tester.startGesture(const Offset(110, 130), pointer: 1);
    await first.moveTo(
      const Offset(230, 230),
      timeStamp: const Duration(milliseconds: 30),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 180));
    _expectFocus(tester, const Offset(230, 230));
    final second = await tester.createGesture(pointer: 2);
    await second.down(
      const Offset(350, 300),
      timeStamp: const Duration(milliseconds: 40),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 121));
    expect(_lens, findsNothing);
    await first.moveTo(
      const Offset(255, 250),
      timeStamp: const Duration(milliseconds: 80),
    );
    await second.moveTo(
      const Offset(375, 320),
      timeStamp: const Duration(milliseconds: 90),
    );
    await tester.pump();
    expect(_lens, findsNothing);
    expect(h.coordinator.fingerState, FingerState.navigating);
    await first.up(timeStamp: const Duration(milliseconds: 100));
    await second.up(timeStamp: const Duration(milliseconds: 110));
    expect(h.editor.page.toJson(), before);
    expect(h.editor.undoCount, 0);
    expect(h.editor.hasTransaction, isFalse);
  });

  _testCanvas(
    'selected lasso drag waits for slop then magnifies and rolls back',
    (tester, h) async {
      h.editor.selectAll();
      await tester.pump();
      final finger = await tester.startGesture(const Offset(180, 190));
      await finger.moveTo(
        const Offset(182, 191),
        timeStamp: const Duration(milliseconds: 20),
      );
      await tester.pump(const Duration(milliseconds: 20));
      expect(_lens, findsNothing);
      await finger.moveTo(
        const Offset(225, 220),
        timeStamp: const Duration(milliseconds: 40),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 180));
      _expectFocus(tester, const Offset(225, 220));
      expect(
        h.editor.page.objects.single.position,
        isNot(const Offset(100, 100)),
      );
      await finger.cancel(timeStamp: const Duration(milliseconds: 60));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 121));
      expect(_lens, findsNothing);
      expect(h.editor.page.objects.single.position, const Offset(100, 100));
      expect(h.editor.undoCount, 0);
    },
  );

  for (final kind in [PointerDeviceKind.mouse, PointerDeviceKind.stylus]) {
    _testCanvas('$kind lasso never shows touch magnifier', (tester, h) async {
      final gesture = await tester.startGesture(
        const Offset(110, 130),
        kind: kind,
      );
      await gesture.moveTo(
        const Offset(250, 250),
        timeStamp: const Duration(milliseconds: 30),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 180));
      expect(_lens, findsNothing);
      await gesture.up(timeStamp: const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 121));
      expect(_lens, findsNothing);
    });
  }

  _testCanvas('touch tap and sub-slop movement do not show magnifier', (
    tester,
    h,
  ) async {
    final finger = await tester.startGesture(const Offset(180, 190));
    await tester.pump(const Duration(milliseconds: 30));
    expect(_lens, findsNothing);
    await finger.moveTo(
      const Offset(182, 191),
      timeStamp: const Duration(milliseconds: 40),
    );
    await tester.pump(const Duration(milliseconds: 30));
    expect(_lens, findsNothing);
    await finger.up(timeStamp: const Duration(milliseconds: 60));
    await tester.pump(const Duration(milliseconds: 180));
    expect(_lens, findsNothing);
    expect(h.editor.selection, contains('shape'));
    expect(h.editor.undoCount, 0);
  });

  testWidgets('lens reversals continue from displayed opacity', (tester) async {
    final position = ValueNotifier<Offset?>(null);
    addTearDown(position.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: LassoMagnifier(position: position)),
      ),
    );
    position.value = const Offset(300, 300);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    final entering = _opacity(tester);
    expect(entering, closeTo(Curves.easeInOutCubic.transform(0.5), 0.001));
    expect(
      find.descendant(of: _lens, matching: find.byType(Opacity)),
      findsNothing,
      reason:
          'The backdrop samples the canvas throughout the fade, without '
          'an Opacity saveLayer isolating its input.',
    );
    position.value = null;
    await tester.pump();
    expect(_opacity(tester), entering);
    await tester.pump(const Duration(milliseconds: 20));
    final leaving = _opacity(tester);
    expect(leaving, lessThan(entering));
    position.value = const Offset(320, 320);
    await tester.pump();
    expect(_opacity(tester), leaving);
    await tester.pump(const Duration(milliseconds: 20));
    expect(_opacity(tester), greaterThan(leaving));
    position.value = null;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 121));
    expect(_lens, findsNothing);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'normal tracking is immediate while boundary avoidance animates',
    (tester) async {
      final position = ValueNotifier<Offset?>(null);
      addTearDown(position.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: LassoMagnifier(position: position)),
        ),
      );
      position.value = const Offset(300, 300);
      await tester.pumpAndSettle();
      final before = tester.getRect(_lens).center;
      position.value = const Offset(310, 310);
      await tester.pump();
      expect(tester.getRect(_lens).center - before, const Offset(10, 10));

      position.value = const Offset(310, 130);
      await tester.pump();
      final initial = tester.getRect(_lens).center;
      final target = lassoMagnifierRect(
        position.value!,
        const Size(156, 96),
        const Rect.fromLTRB(8, 8, 792, 592),
        const [],
      ).center;
      expect((initial - target).distance, greaterThan(100));
      await tester.pump(const Duration(milliseconds: 110));
      final midway = tester.getRect(_lens).center;
      expect(midway.dy, greaterThan(initial.dy));
      expect(midway.dy, lessThan(target.dy));
      final lens = tester.widget<LassoMagnifierLens>(_lens);
      expect(midway + lens.focalPointOffset, position.value);

      // Reverse mid-flight: preserve the displayed relative offset, not the old
      // animation's origin or destination, while still following the finger.
      final relative = midway - position.value!;
      position.value = const Offset(310, 310);
      await tester.pump();
      expect(tester.getRect(_lens).center - position.value!, relative);
      await tester.pumpAndSettle();
      expect(tester.getRect(_lens).center, const Offset(310, 226));
      await tester.pumpWidget(const SizedBox());
    },
  );

  group('lens safe placement', () {
    const safe = Rect.fromLTRB(8, 32, 382, 812);
    const size = Size(156, 96);
    for (final point in [
      const Offset(195, 33),
      const Offset(195, 811),
      const Offset(9, 400),
      const Offset(381, 400),
    ]) {
      test('stays inside safe area at $point', () {
        final lens = lassoMagnifierRect(point, size, safe, const []);
        expect(lens.size, size);
        expect(lens.left, greaterThanOrEqualTo(safe.left));
        expect(lens.top, greaterThanOrEqualTo(safe.top));
        expect(lens.right, lessThanOrEqualTo(safe.right));
        expect(lens.bottom, lessThanOrEqualTo(safe.bottom));
        expect(
          lens.overlaps(Rect.fromCircle(center: point, radius: 24)),
          isFalse,
        );
      });
    }
    test('avoids top, bottom, left and right toolbar obstacles', () {
      const point = Offset(195, 400);
      const bars = [
        Rect.fromLTWH(8, 240, 374, 100),
        Rect.fromLTWH(8, 460, 374, 100),
        Rect.fromLTWH(8, 32, 151, 780),
        Rect.fromLTWH(231, 32, 151, 780),
      ];
      for (final bar in bars) {
        final lens = lassoMagnifierRect(point, size, safe, [bar]);
        expect(lens.overlaps(bar), isFalse, reason: 'toolbar: $bar');
      }
      final lens = lassoMagnifierRect(point, size, safe, bars.take(2));
      expect(bars.take(2).any(lens.overlaps), isFalse);
    });
  });
}
