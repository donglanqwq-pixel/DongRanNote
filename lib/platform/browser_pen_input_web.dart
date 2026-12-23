import 'dart:js_interop';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:web/web.dart' as web;

import 'browser_pen_angles.dart';

extension type _OptionalPenEvent(JSObject _) implements JSObject {
  external double get clientX;
  external double get clientY;
  external double? get altitudeAngle;
  external double? get azimuthAngle;
  external JSFunction? get getCoalescedEvents;
}

typedef _SampleKey = ({int micros, Offset position, String phase, int? viewId});
typedef _Sample = ({int pointerId, BrowserPenAngles? angles});

/// Read-only DOM supplement for angles omitted by Flutter's Web pointer adapter.
/// Samples live only in a bounded in-memory matching window; unmatched events
/// keep Flutter's fields. No event is cancelled, replayed, persisted or sent.
class BrowserPenInput {
  static const _capacity = 512;
  static const _phases = [
    'pointerdown',
    'pointermove',
    'pointerup',
    'pointercancel',
  ];
  final _samples = <_SampleKey, _Sample>{};
  JSFunction? _listener;

  void start() {
    if (_listener != null) return;
    final listener = ((web.PointerEvent event) {
      if (event.pointerType != 'pen') return;
      final target = event.target;
      final root = target != null && target.isA<web.Element>()
          ? (target as web.Element).closest('flutter-view')
          : null;
      final bounds = root?.getBoundingClientRect();
      final origin = Offset(bounds?.left ?? 0, bounds?.top ?? 0);
      final viewId = int.tryParse(root?.getAttribute('flt-view-id') ?? '');
      final coalesced = _OptionalPenEvent(event).getCoalescedEvents == null
          ? <web.PointerEvent>[]
          : event.getCoalescedEvents().toDart;
      // Mirror the engine's expansion: a nonempty coalesced list replaces the
      // parent event. Its children inherit the parent's pointer and event phase.
      for (final sample in coalesced.isEmpty ? [event] : coalesced) {
        final position = _OptionalPenEvent(sample);
        final ms = sample.timeStamp;
        final wholeMs = ms.toInt();
        final key = (
          micros: wholeMs * 1000 + ((ms - wholeMs) * 1000).toInt(),
          position: Offset(position.clientX, position.clientY) - origin,
          phase: event.type,
          viewId: viewId,
        );
        final previous = _samples[key];
        final angles = _angles(sample);
        // Flutter merges pen device IDs. Refuse a collision between different
        // physical pointers rather than lend one pen's angles to another.
        // Timestamp quantization can also alias stationary angle changes;
        // conflicting samples at one key remain unmatched.
        _samples[key] = (
          pointerId: previous != null && previous.pointerId != event.pointerId
              ? -1
              : event.pointerId,
          angles:
              previous == null ||
                  (previous.angles?.tilt == angles?.tilt &&
                      previous.angles?.orientation == angles?.orientation)
              ? angles
              : null,
        );
        if (_samples.length > _capacity) _samples.remove(_samples.keys.first);
      }
    }).toJS;
    _listener = listener;
    for (final phase in _phases) {
      web.window.addEventListener(
        phase,
        listener,
        web.AddEventListenerOptions(capture: true, passive: true),
      );
    }
  }

  BrowserPenAngles? match(PointerEvent event) {
    if (event.kind != PointerDeviceKind.stylus &&
        event.kind != PointerDeviceKind.invertedStylus) {
      return null;
    }
    final phase = switch (event) {
      PointerDownEvent() => 'pointerdown',
      PointerMoveEvent() => 'pointermove',
      PointerUpEvent() => 'pointerup',
      PointerCancelEvent() => 'pointercancel',
      _ => null,
    };
    if (phase == null || event.synthesized) return null;
    final key = (
      micros: event.timeStamp.inMicroseconds,
      position: event.position,
      phase: phase,
      viewId: event.viewId,
    );
    final sample =
        _samples[key] ??
        _samples[(
          micros: key.micros,
          position: key.position,
          phase: key.phase,
          viewId: null,
        )];
    return sample == null || sample.pointerId == -1 ? null : sample.angles;
  }

  void dispose() {
    final listener = _listener;
    if (listener != null) {
      for (final phase in _phases) {
        web.window.removeEventListener(
          phase,
          listener,
          web.EventListenerOptions(capture: true),
        );
      }
    }
    _listener = null;
    _samples.clear();
  }
}

BrowserPenAngles? _angles(web.PointerEvent event) {
  final optional = _OptionalPenEvent(event);
  final altitude = optional.altitudeAngle;
  final azimuth = optional.azimuthAngle;
  if (altitude != null &&
      altitude.isFinite &&
      altitude >= 0 &&
      altitude <= math.pi / 2 &&
      azimuth != null &&
      azimuth.isFinite &&
      azimuth >= 0 &&
      azimuth <= math.pi * 2) {
    return BrowserPenAngles(
      tilt: math.pi / 2 - altitude,
      orientation: azimuth - math.pi / 2,
    );
  }
  final x = event.tiltX;
  final y = event.tiltY;
  if (x.abs() > 90 || y.abs() > 90) return null;
  if (x == 0 && y == 0) {
    return const BrowserPenAngles(tilt: 0, orientation: 0);
  }
  final tx = math.tan(x * math.pi / 180);
  final ty = math.tan(y * math.pi / 180);
  return BrowserPenAngles(
    tilt: math.atan(math.sqrt(tx * tx + ty * ty)),
    orientation: math.atan2(ty, tx) - math.pi / 2,
  );
}
