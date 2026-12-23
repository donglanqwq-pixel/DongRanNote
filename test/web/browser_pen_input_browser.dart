import 'dart:js_interop';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/interaction.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/viewport.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:lightweight_notes/platform/browser_pen_input.dart';
import 'package:web/web.dart' as web;

@JS('Object.defineProperty')
external JSObject _defineProperty(
  JSObject object,
  JSString name,
  JSObject descriptor,
);

void _override(web.PointerEvent event, String name, JSAny? value) {
  _defineProperty(
    event,
    name.toJS,
    {'value': value, 'configurable': true}.jsify()! as JSObject,
  );
}

Duration _stamp(web.PointerEvent event) {
  final whole = event.timeStamp.toInt();
  return Duration(
    microseconds: whole * 1000 + ((event.timeStamp - whole) * 1000).toInt(),
  );
}

web.PointerEvent _pen({
  int x = 120,
  int y = 180,
  int tiltX = 0,
  int tiltY = 0,
  int id = 7,
  String type = 'pointermove',
  String pointerType = 'pen',
}) => web.PointerEvent(
  type,
  web.PointerEventInit(
    pointerType: pointerType,
    pointerId: id,
    clientX: x,
    clientY: y,
    tiltX: tiltX,
    tiltY: tiltY,
    bubbles: true,
    cancelable: true,
  ),
);

PointerEvent _flutter(
  web.PointerEvent event, {
  Duration? stamp,
  Offset? position,
  PointerDeviceKind kind = PointerDeviceKind.stylus,
}) => switch (event.type) {
  'pointerdown' => PointerDownEvent(
    pointer: 31,
    kind: kind,
    position:
        position ?? Offset(event.clientX.toDouble(), event.clientY.toDouble()),
    timeStamp: stamp ?? _stamp(event),
  ),
  'pointerup' => PointerUpEvent(
    pointer: 31,
    kind: kind,
    position:
        position ?? Offset(event.clientX.toDouble(), event.clientY.toDouble()),
    timeStamp: stamp ?? _stamp(event),
  ),
  _ => PointerMoveEvent(
    pointer: 31,
    kind: kind,
    position:
        position ?? Offset(event.clientX.toDouble(), event.clientY.toDouble()),
    timeStamp: stamp ?? _stamp(event),
  ),
};

void main() {
  testWidgets(
    'NoteCanvas supplements only matched pen angles and preserves local position',
    (tester) async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final editor = EditorController(Notebook.blank(width: 400, height: 400));
      final media = MediaService(repo);
      final viewport = ViewportController();
      final coordinator = InteractionCoordinator(
        viewport: viewport,
        onAction: (_) {},
      );
      final key = GlobalKey<NoteCanvasState>();
      await tester.pumpWidget(
        MaterialApp(
          home: NoteCanvas(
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
      );
      await tester.pumpAndSettle();
      final event = _pen(type: 'pointerdown', tiltX: -45, tiltY: 45);
      _override(event, 'altitudeAngle', (math.pi / 6).toJS);
      _override(event, 'azimuthAngle', (math.pi * 1.25).toJS);
      web.document.body!.dispatchEvent(event);
      final flutter = PointerDownEvent(
        pointer: 41,
        kind: PointerDeviceKind.stylus,
        position: const Offset(120, 180),
        timeStamp: _stamp(event),
        pressure: .7,
        pressureMin: 0,
        pressureMax: 1,
        tilt: -.4,
        orientation: -.8,
      ).transformed(Matrix4.translationValues(-30, -40, 0));
      final sample = key.currentState!.sample(flutter);
      expect(sample.position, const Offset(90, 140));
      expect(sample.pressure, .7);
      expect(sample.tilt, closeTo(math.pi / 3, 1e-10));
      expect(sample.orientation, closeTo(math.pi * .75, 1e-10));
      for (final kind in [PointerDeviceKind.mouse, PointerDeviceKind.touch]) {
        final unchanged = key.currentState!.sample(
          PointerDownEvent(
            kind: kind,
            position: const Offset(120, 180),
            timeStamp: _stamp(event),
            tilt: .2,
            orientation: -.5,
          ),
        );
        expect(unchanged.tilt, .2);
        expect(unchanged.orientation, -.5);
      }
      final unmatched = key.currentState!.sample(
        const PointerDownEvent(
          kind: PointerDeviceKind.stylus,
          position: Offset(30, 40),
          tilt: .3,
          orientation: .6,
        ),
      );
      expect(unmatched.tilt, .3);
      expect(unmatched.orientation, .6);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      coordinator.dispose();
      viewport.dispose();
      editor.dispose();
      media.dispose();
      await repo.close();
    },
  );

  test('embedded Flutter view origin and view identity are matched', () {
    final input = BrowserPenInput()..start();
    addTearDown(input.dispose);
    final root = web.document.createElement('flutter-view');
    root.setAttribute('flt-view-id', '44');
    root.setAttribute(
      'style',
      'position:fixed;left:33px;top:47px;width:200px;height:200px',
    );
    web.document.body!.appendChild(root);
    addTearDown(() => root.remove());
    final event = _pen(tiltY: 45);
    root.dispatchEvent(event);
    final bounds = root.getBoundingClientRect();
    final position = Offset(120 - bounds.left, 180 - bounds.top);
    expect(
      input.match(
        PointerMoveEvent(
          viewId: 44,
          kind: PointerDeviceKind.stylus,
          position: position,
          timeStamp: _stamp(event),
        ),
      ),
      isNotNull,
    );
    expect(
      input.match(
        PointerMoveEvent(
          viewId: 45,
          kind: PointerDeviceKind.stylus,
          position: position,
          timeStamp: _stamp(event),
        ),
      ),
      isNull,
    );
  });
  test('real DOM pen spherical angles win and are never consumed', () {
    final input = BrowserPenInput()..start();
    addTearDown(input.dispose);
    final event = _pen(tiltX: 60, tiltY: -60);
    _override(event, 'altitudeAngle', (math.pi / 6).toJS);
    _override(event, 'azimuthAngle', (math.pi * 1.25).toJS);
    web.document.body!.dispatchEvent(event);
    final result = input.match(_flutter(event))!;
    expect(result.tilt, closeTo(math.pi / 3, 1e-10));
    expect(result.orientation, closeTo(math.pi * .75, 1e-10));
    expect(event.defaultPrevented, false);
    expect(input.match(_flutter(event))!.tilt, result.tilt);
  });

  test('tiltX/Y fallback covers every quadrant and vertical pen', () {
    final input = BrowserPenInput()..start();
    addTearDown(input.dispose);
    for (final (x, y, expectedTilt, expectedOrientation) in [
      (45, 45, .9553166181245093, -math.pi / 4),
      (-45, 45, .9553166181245093, math.pi / 4),
      (-45, -45, .9553166181245093, -math.pi * 1.25),
      (45, -45, .9553166181245093, -math.pi * .75),
      (0, 0, 0.0, 0.0),
      (90, 0, math.pi / 2, -math.pi / 2),
      (0, -90, math.pi / 2, -math.pi),
    ]) {
      final event = _pen(tiltX: x, tiltY: y, x: 200 + x, y: 200 + y);
      _override(event, 'altitudeAngle', null);
      _override(event, 'azimuthAngle', null);
      web.document.body!.dispatchEvent(event);
      final result = input.match(_flutter(event))!;
      expect(result.tilt, closeTo(expectedTilt, 1e-10));
      expect(result.orientation, closeTo(expectedOrientation, 1e-10));
    }
  });
  test('invalid spherical fields use tilt fallback', () {
    final input = BrowserPenInput()..start();
    addTearDown(input.dispose);
    final event = _pen(tiltY: -45);
    _override(event, 'altitudeAngle', double.nan.toJS);
    _override(event, 'azimuthAngle', 10.toJS);
    web.document.body!.dispatchEvent(event);
    final result = input.match(_flutter(event))!;
    expect(result.tilt, closeTo(math.pi / 4, 1e-10));
    expect(result.orientation, closeTo(-math.pi, 1e-10));
  });

  test('exact timestamp position and phase prevent borrowing prior angles', () {
    final input = BrowserPenInput()..start();
    addTearDown(input.dispose);
    final event = _pen(tiltX: -45);
    web.document.body!.dispatchEvent(event);
    expect(input.match(_flutter(event)), isNotNull);
    expect(
      input.match(
        _flutter(event, stamp: _stamp(event) + const Duration(microseconds: 1)),
      ),
      isNull,
    );
    expect(
      input.match(_flutter(event, position: const Offset(121, 180))),
      isNull,
    );
    expect(
      input.match(
        PointerDownEvent(
          position: const Offset(120, 180),
          kind: PointerDeviceKind.stylus,
          timeStamp: _stamp(event),
        ),
      ),
      isNull,
    );
    expect(input.match(_flutter(event, kind: PointerDeviceKind.mouse)), isNull);
    expect(input.match(_flutter(event, kind: PointerDeviceKind.touch)), isNull);
  });

  test('fractional DOM pen coordinates match without rounding', () {
    final input = BrowserPenInput()..start();
    addTearDown(input.dispose);
    final e = _pen(tiltX: 30);
    const point = Offset(120.25, 180.75);
    _override(e, 'clientX', point.dx.toJS);
    _override(e, 'clientY', point.dy.toJS);
    web.document.body!.dispatchEvent(e);
    expect(input.match(_flutter(e, position: point)), isNotNull);
    expect(input.match(_flutter(e, position: const Offset(120, 180))), isNull);
  });

  test('coalesced DOM children retain own timestamp position and angles', () {
    final input = BrowserPenInput()..start();
    addTearDown(input.dispose);
    final a = _pen(x: 150, tiltX: -45);
    final b = _pen(x: 170, tiltY: 45);
    _override(a, 'timeStamp', 1234.125.toJS);
    _override(b, 'timeStamp', 1234.875.toJS);
    final event = _pen(x: 190, tiltX: 80);
    _override(event, 'getCoalescedEvents', (() => [a, b].toJS).toJS);
    web.document.body!.dispatchEvent(event);
    expect(input.match(_flutter(a))!.tilt, closeTo(math.pi / 4, .001));
    expect(input.match(_flutter(a))!.orientation, closeTo(math.pi / 2, .001));
    expect(input.match(_flutter(b))!.orientation, closeTo(0, .001));
    expect(input.match(_flutter(event)), isNull);
  });

  test(
    'unsupported coalescing is safe; mouse touch and disposal are inert',
    () {
      final input = BrowserPenInput()
        ..start()
        ..start();
      final pen = _pen(type: 'pointerdown', tiltX: 30);
      _override(pen, 'getCoalescedEvents', null);
      web.document.body!.dispatchEvent(pen);
      expect(input.match(_flutter(pen)), isNotNull);
      for (final type in ['mouse', 'touch']) {
        final event = _pen(x: 300, pointerType: type);
        web.document.body!.dispatchEvent(event);
        expect(input.match(_flutter(event)), isNull);
      }
      input.dispose();
      expect(input.match(_flutter(pen)), isNull);
      web.document.body!.dispatchEvent(pen);
      expect(input.match(_flutter(pen)), isNull);
    },
  );

  test('timestamp-quantized stationary angle collisions remain unmatched', () {
    final input = BrowserPenInput()..start();
    addTearDown(input.dispose);
    final a = _pen(tiltX: 45), b = _pen(tiltY: 45);
    _override(b, 'timeStamp', a.timeStamp.toJS);
    final parent = _pen(x: 190);
    _override(parent, 'getCoalescedEvents', (() => [a, b].toJS).toJS);
    web.document.body!.dispatchEvent(parent);
    expect(input.match(_flutter(a)), isNull);
    expect(input.match(_flutter(b)), isNull);
  });
  test('colliding physical pen ids do not share orientation', () {
    final input = BrowserPenInput()..start();
    addTearDown(input.dispose);
    final a = _pen(id: 7, tiltX: 45), b = _pen(id: 8, tiltY: 45);
    _override(b, 'timeStamp', a.timeStamp.toJS);
    web.document.body!.dispatchEvent(a);
    web.document.body!.dispatchEvent(b);
    expect(input.match(_flutter(a)), isNull);
    expect(input.match(_flutter(b)), isNull);
  });
}
