import 'dart:math' as math;
import 'dart:ui';

const eraserMaxMultipliers = <double>[1.5, 2, 2.5, 3, 4, 5];
const defaultEraserMaxMultiplier = 2.5;

double eraserMaxMultiplier(Map<String, dynamic> settings) =>
    (settings['eraserMaxMultiplier'] as num?)?.toDouble() ??
    defaultEraserMaxMultiplier;

/// Experimental, conservative screen-space scrub detector. Constant memory and
/// work per sample; never resamples, shifts, or retrospectively erases a path.
class AdaptiveEraser {
  Offset? _anchor, _direction;
  int? _lastTime, _anchorTime, _lastTurn;
  int _turns = 0;
  double multiplier = 1;

  void reset() {
    _anchor = _direction = null;
    _lastTime = _anchorTime = _lastTurn = null;
    _turns = 0;
    multiplier = 1;
  }

  double add(
    Offset screenPosition,
    Duration timestamp, {
    double maximum = defaultEraserMaxMultiplier,
  }) {
    final now = timestamp.inMicroseconds;
    if (!screenPosition.dx.isFinite ||
        !screenPosition.dy.isFinite ||
        (_lastTime != null && now <= _lastTime!)) {
      return multiplier;
    }
    final dt = _lastTime == null ? 0.0 : (now - _lastTime!) / 1000000;
    _lastTime = now;
    if (_anchor == null || dt > .45) {
      reset();
      _anchor = screenPosition;
      _anchorTime = _lastTime = now;
      return multiplier;
    }
    final delta = screenPosition - _anchor!;
    final distance = delta.distance;
    if (distance >= 12) {
      final direction = delta / distance;
      final elapsed = (now - _anchorTime!) / 1000000;
      final fast = elapsed > 0 && distance / elapsed >= 200;
      final opposite =
          _direction != null &&
          direction.dx * _direction!.dx + direction.dy * _direction!.dy < -.65;
      if (fast && opposite) {
        _turns = _lastTurn != null && now - _lastTurn! <= 450000
            ? _turns + 1
            : 1;
        _lastTurn = now;
      } else if (!fast) {
        _turns = 0;
      }
      _anchor = screenPosition;
      _anchorTime = now;
      _direction = direction;
    }
    final active =
        _turns >= 3 && _lastTurn != null && now - _lastTurn! <= 300000;
    // Ramp instead of a sudden large destructive jump.
    multiplier = active
        ? math.min(maximum, multiplier + dt * 5)
        : math.max(1, multiplier - dt * 6);
    return multiplier;
  }
}
