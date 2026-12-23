import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:web/web.dart' as web;
import 'package:lightweight_notes/platform/browser_wheel_zoom.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/interaction.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/viewport.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

void main() {
  testWidgets(
    'canvas pinch zoom anchors once and ignores overlays and outside',
    (tester) async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final editor = EditorController(Notebook.blank(width: 400, height: 400));
      final media = MediaService(repo);
      final viewport = ViewportController();
      final key = GlobalKey<NoteCanvasState>();
      final coordinator = InteractionCoordinator(
        viewport: viewport,
        onAction: (action) => key.currentState?.handleAction(action),
        isSelectedHit: (point) => key.currentState?.selectedHit(point) ?? false,
      );
      var overlay = false;
      late StateSetter update;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                update = setState;
                return Stack(
                  children: [
                    Positioned(
                      left: 80,
                      top: 50,
                      width: 500,
                      height: 400,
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
                    if (overlay)
                      Positioned(
                        left: 200,
                        top: 120,
                        width: 200,
                        height: 220,
                        child: Container(color: Colors.black),
                      ),
                  ],
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final position = tester.getCenter(
        find.byKey(const ValueKey('note-canvas')),
      );
      final local = position - const Offset(80, 50);
      final anchor = viewport.screenToDocument(local);
      final scale = viewport.scale;
      web.WheelEvent wheel(Offset p) {
        final event = web.WheelEvent(
          'wheel',
          web.WheelEventInit(
            ctrlKey: true,
            deltaY: -120,
            clientX: p.dx.round(),
            clientY: p.dy.round(),
            cancelable: true,
            bubbles: true,
          ),
        );
        web.document.elementFromPoint(p.dx, p.dy)!.dispatchEvent(event);
        return event;
      }

      expect(wheel(position).defaultPrevented, true);
      await tester.pump();
      expect(viewport.scale, closeTo(scale * math.exp(120 / 420), 1e-8));
      expect(
        (viewport.screenToDocument(local) - anchor).distance,
        lessThan(1e-8),
      );
      final zoomed = viewport.scale;
      update(() => overlay = true);
      await tester.pump();
      // Flutter's DOM input layer may independently prevent browser scrolling;
      // this panel must not receive the canvas zoom action.
      wheel(position);
      await tester.pump();
      expect(viewport.scale, zoomed);
      wheel(const Offset(10, 10));
      await tester.pump();
      expect(viewport.scale, zoomed);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      coordinator.dispose();
      viewport.dispose();
      editor.dispose();
      media.dispose();
      await repo.close();
    },
  );

  test('pinch ctrlKey works without a keyboard event and is consumed once', () {
    final received = <(Offset, double)>[];
    final remove = installBrowserWheelZoom((position, delta) {
      received.add((position, delta));
      return true;
    });
    final event = web.WheelEvent(
      'wheel',
      web.WheelEventInit(
        ctrlKey: true,
        deltaY: -60,
        clientX: 150,
        clientY: 240,
        cancelable: true,
      ),
    );
    web.window.dispatchEvent(event);
    expect(received, [(const Offset(150, 240), -60.0)]);
    expect(event.defaultPrevented, true);
    remove();
    web.window.dispatchEvent(event);
    expect(received.length, 1);
  });

  test('normal scroll and declined locations preserve normal dispatch', () {
    var calls = 0;
    final remove = installBrowserWheelZoom((position, delta) {
      calls++;
      return false;
    });
    final scroll = web.WheelEvent(
      'wheel',
      web.WheelEventInit(deltaY: 50, cancelable: true),
    );
    web.window.dispatchEvent(scroll);
    expect(calls, 0);
    expect(scroll.defaultPrevented, false);
    final outside = web.WheelEvent(
      'wheel',
      web.WheelEventInit(ctrlKey: true, deltaY: 50, cancelable: true),
    );
    web.window.dispatchEvent(outside);
    expect(calls, 1);
    expect(outside.defaultPrevented, false);
    remove();
  });
}
