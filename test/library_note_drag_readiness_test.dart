import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/platform/browser_note_drag.dart'
    show DragFileOffer;
import 'package:lightweight_notes/ui/library_note_drag.dart';

void main() {
  {
    testFlutterDragWidgets(
      'uncached drag returns the fallback preview with cancellation motion',
      (tester) async {
        final key = GlobalKey();
        final coordinator = LibraryNoteDragCoordinator(
          enabled: () => true,
          onStart: (_) {},
          onEnd: () {},
          onHover: (_) {},
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 140,
                  height: 168,
                  child: LibraryNoteDragSource(
                    key: key,
                    id: 'cold-note',
                    enabled: false,
                    coordinator: coordinator,
                    aspectRatio: 1,
                    revision: 1,
                    file: DragFileOffer(
                      'note.dlnote',
                      'application/octet-stream',
                      1,
                      () async => null,
                    ),
                    builder: (_, _) =>
                        const ColoredBox(color: Colors.lightBlue),
                  ),
                ),
              ),
            ),
          ),
        );
        final center = tester.getCenter(find.byKey(key));
        final mouse = await tester.startGesture(
          center,
          kind: PointerDeviceKind.mouse,
        );
        await mouse.moveBy(const Offset(200, -60));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 14));
        final active = find.byKey(const ValueKey('library-drag-preview'));
        expect(active, findsOneWidget);
        final end = tester.getRect(active);
        expect(end.width, lessThan(64));
        await mouse.up();
        await tester.pump();
        final returning = find.byKey(
          const ValueKey('library-drag-return-preview'),
        );
        expect(active, findsNothing);
        {
          expect(returning, findsOneWidget);
          final first = tester.getRect(returning);
          expect((first.topLeft - end.topLeft).distance, lessThan(.01));
          expect(first.width, closeTo(end.width, .01));
          final initialDistance =
              (tester.getCenter(returning) - center).distance;
          await tester.pump(const Duration(milliseconds: 60));
          expect(
            (tester.getCenter(returning) - center).distance,
            lessThan(initialDistance),
          );
          await tester.pump(const Duration(milliseconds: 65));
          await tester.pump();
          expect(returning, findsNothing);
        }
        await tester.pumpWidget(const SizedBox());
        coordinator.dispose();
      },
    );
  }

  for (final kind in [PointerDeviceKind.touch, PointerDeviceKind.mouse]) {
    testFlutterDragWidgets(
      '$kind fallback waits for real pixels while taps and scroll remain available',
      (tester) async {
        var contentReady = false;
        var starts = 0, taps = 0;
        final revision = Object();
        final sourceKey = GlobalKey();
        final scroll = ScrollController();
        late StateSetter update;
        final coordinator = LibraryNoteDragCoordinator(
          enabled: () => true,
          onStart: (_) => starts++,
          onEnd: () {},
          onHover: (_) {},
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: StatefulBuilder(
                builder: (context, setState) {
                  update = setState;
                  return SingleChildScrollView(
                    controller: scroll,
                    child: Column(
                      children: [
                        const SizedBox(height: 60),
                        Center(
                          child: SizedBox(
                            width: 120,
                            height: 180,
                            child: LibraryNoteDragSource(
                              key: sourceKey,
                              id: 'waiting-cover',
                              enabled: true,
                              coordinator: coordinator,
                              aspectRatio: 2 / 3,
                              revision: revision,
                              builder: (previewKey, ready) => GestureDetector(
                                onTap: () => taps++,
                                child: LibraryDragPreviewBoundary(
                                  key: previewKey,
                                  onPaintReady: contentReady ? ready : null,
                                  child: ColoredBox(
                                    color: contentReady
                                        ? Colors.white
                                        : Colors.grey,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 1200),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final draggable = find.byWidgetPredicate(
          (w) => w is Draggable<String> && w.data == 'waiting-cover',
        );
        expect(
          tester.widget<Draggable<String>>(draggable).maxSimultaneousDrags,
          0,
        );
        final tap = await tester.startGesture(
          tester.getCenter(find.byKey(sourceKey)),
          kind: kind,
        );
        await tap.up();
        await tester.pump();
        expect(taps, 1);
        if (kind == PointerDeviceKind.touch) {
          final swipe = await tester.startGesture(
            tester.getCenter(find.byKey(sourceKey)),
            kind: kind,
          );
          await swipe.moveBy(const Offset(0, -70));
          await tester.pump();
          await swipe.moveBy(const Offset(0, -30));
          await tester.pump();
          await swipe.up();
          await tester.pumpAndSettle();
          expect(scroll.offset, greaterThan(0));
          scroll.jumpTo(0);
          await tester.pumpAndSettle();
        }
        final waiting = await tester.startGesture(
          tester.getCenter(find.byKey(sourceKey)),
          kind: kind,
        );
        await tester.pump(const Duration(milliseconds: 600));
        await waiting.moveBy(const Offset(35, 0));
        await tester.pump();
        expect(
          find.byKey(const ValueKey('library-drag-preview')),
          findsNothing,
        );
        expect(starts, 0);
        await waiting.cancel();
        await tester.pumpAndSettle();
        update(() => contentReady = true);
        await tester.pumpAndSettle();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();
        expect(
          tester.widget<Draggable<String>>(draggable).maxSimultaneousDrags,
          1,
        );
        final ready = await tester.startGesture(
          tester.getCenter(find.byKey(sourceKey)),
          kind: kind,
        );
        if (kind == PointerDeviceKind.touch) {
          await tester.pump(const Duration(milliseconds: 499));
          expect(
            find.byKey(const ValueKey('library-drag-preview')),
            findsNothing,
          );
          await tester.pump(const Duration(milliseconds: 1));
          expect(
            find.byKey(const ValueKey('library-drag-preview')),
            findsNothing,
          );
        }
        await ready.moveBy(const Offset(35, 0));
        await tester.pump();
        final preview = find.byKey(const ValueKey('library-drag-preview'));
        expect(preview, findsOneWidget);
        expect(
          tester
              .widget<RawImage>(
                find.descendant(of: preview, matching: find.byType(RawImage)),
              )
              .image,
          isNotNull,
        );
        expect(starts, 1);
        await ready.cancel();
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox());
        coordinator.dispose();
        scroll.dispose();
        expect(tester.takeException(), isNull);
      },
    );
  }
}

// These assertions inspect Flutter avatars, not an operating-system drag session.
void testFlutterDragWidgets(
  String description,
  Future<void> Function(WidgetTester) body,
) {
  testWidgets(description, (tester) async {
    final previous = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    try {
      await body(tester);
    } finally {
      debugDefaultTargetPlatformOverride = previous;
    }
  });
}
