import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui';

/// Per-translation intent and grid hysteresis, measured in screen pixels.
class SelectionMoveSnap {
  final _motion = Queue<({Offset delta, int time, double distance})>();
  bool _fine = false;
  int? _slowSince;
  double _distance = 0;
  Offset _correction = Offset.zero;
  double? _gridX, _gridY;

  void reset() {
    _motion.clear();
    _fine = false;
    _slowSince = null;
    _distance = 0;
    _correction = Offset.zero;
    _gridX = _gridY = null;
  }

  void begin(Duration time) {
    reset();
    _motion.add((delta: Offset.zero, time: time.inMicroseconds, distance: 0));
  }

  Offset update({
    required Offset delta,
    required Offset center,
    required double scale,
    required Duration time,
  }) {
    if (_motion.isEmpty) return delta;
    final now = time.inMicroseconds;
    final previous = _motion.last;
    final screenDelta = delta * scale;
    final step = (screenDelta - previous.delta).distance;
    if (now <= previous.time) {
      // Missing or repeated timestamps cannot establish slow movement intent.
      return delta + _correction / scale;
    }
    _distance += step;
    _motion.add((delta: screenDelta, time: now, distance: _distance));
    while (_motion.length > 2 && now - _motion.elementAt(1).time >= 120000) {
      _motion.removeFirst();
    }
    final first = _motion.first;
    final distance = _distance - first.distance;
    final speed = distance * 1000000 / (now - first.time);
    final wasFine = _fine;
    if (_fine && (speed >= 180 || distance >= 32)) {
      _fine = false;
      _slowSince = null;
      _gridX = _gridY = null;
    } else if (!_fine) {
      if (speed <= 80 && distance <= 24) {
        _slowSince ??= previous.time;
        if (now - _slowSince! >= 100000) _fine = true;
      } else {
        _slowSince = null;
      }
    }
    if (_fine) {
      final point = center + delta;
      _gridX = _axisTarget(point.dx, _gridX, scale);
      _gridY = _axisTarget(point.dy, _gridY, scale);
      _correction = Offset(
        _gridX == null ? 0 : (_gridX! - point.dx) * scale,
        _gridY == null ? 0 : (_gridY! - point.dy) * scale,
      );
    } else if (!wasFine) {
      // Keep the current displayed offset on release, then shed it gradually
      // over subsequent travel instead of jumping back to the raw drag path.
      _correction *= math.max(0, 1 - step / 24);
    }
    return delta + _correction / scale;
  }

  double? _axisTarget(double point, double? target, double scale) {
    if (target != null && (point - target).abs() * scale <= 10) return target;
    final nearest = (point / 24).round() * 24.0;
    return (point - nearest).abs() * scale < 6 ? nearest : null;
  }
}
