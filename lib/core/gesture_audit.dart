import 'dart:collection';
import 'dart:convert';
import 'dart:ui';

import 'package:flutter/foundation.dart';

import 'viewport.dart';

/// Local, bounded navigation diagnostics. Never receives a notebook, text,
/// stroke, document ID, file path, or user/account identifier.
enum GestureAuditOperation {
  partialErase,
  wholeErase,
  scribbleErase,
  scribbleIntent,
  // CPU work through fade preparation, not a pixel-presentation timestamp.
  scribblePipeline,
}

class GestureAudit {
  GestureAudit({this.capacity = 12000, int Function()? nowMicros})
    : assert(capacity > 0),
      _nowMicros =
          nowMicros ?? (Stopwatch()..start()).elapsedMicrosecondsGetter;

  static final instance = GestureAudit();
  final int capacity;
  final int Function() _nowMicros;
  final Queue<Map<String, Object?>> _events = Queue();
  final Set<int> _active = {};
  final Map<int, int> _recentActivity = {};
  bool _enabled = true;
  int _nextCanvas = 0, _sequence = 0, _dropped = 0;
  int _lastFrameNumber = -1;
  int? _epoch;
  bool get enabled => _enabled;
  int get count => _events.length;
  int get dropped => _dropped;
  bool get hasActiveGesture => _enabled && _active.isNotEmpty;
  int createCanvas() => ++_nextCanvas;

  void setEnabled(bool value) {
    if (_enabled == value) return;
    _enabled = value;
    // Disabling is also the privacy stop: no old contact data is retained.
    if (!value) clear();
  }

  void clear() {
    _events.clear();
    _active.clear();
    _recentActivity.clear();
    _sequence = _dropped = 0;
    _epoch = null;
  }

  void _add(String type, Map<String, Object?> values) {
    if (!_enabled) return;
    final now = _nowMicros();
    _epoch ??= now;
    if (_events.length == capacity) {
      _events.removeFirst();
      _dropped++;
    }
    _events.add({
      'seq': _sequence++,
      't_us': now - _epoch!,
      'type': type,
      ...values,
    });
  }

  /// Stroke lifecycle diagnostics deliberately exclude coordinates, pressure,
  /// text, object IDs and raw samples. A missing down/up/action pair separates
  /// browser cancellation from application rejection and commit failures.
  void inputBoundary(int canvas, {
    required String phase,
    required String device,
    int? pointer,
    int? eventMicros,
    String? tool,
    int? samples,
    int? objectsBefore,
    int? objectsAfter,
    bool? handlerCompleted,
    String? rejectionReason,
    bool? blocked,
    bool? ownsInput,
  }) {
    _add('input-boundary', {
      'canvas': canvas,
      'phase': phase,
      'device': device,
      'pointer': ?pointer,
      'event_us': ?eventMicros,
      'tool': ?tool,
      'samples': ?samples,
      'objects_before': ?objectsBefore,
      'objects_after': ?objectsAfter,
      'handler_completed': ?handlerCompleted,
      'rejection_reason': ?rejectionReason,
      'blocked': ?blocked,
      'owns_input': ?ownsInput,
    });
  }

  static List<double?> _offset(Offset p) => [
    p.dx.isFinite ? p.dx : null,
    p.dy.isFinite ? p.dy : null,
  ];
  static List<double> _view(ViewportSnapshot v) => [
    v.translation.dx,
    v.translation.dy,
    v.scale,
    v.rotation,
  ];

  void start(
    int canvas, {
    required bool trackpad,
    bool singleTouch = false,
    required Size size,
    required double pixelRatio,
    required ViewportSnapshot viewport,
    required Map<int, Offset> contacts,
    required int objectCount,
    required int pageCount,
  }) {
    if (!_enabled) return;
    _active.add(canvas);
    _add('start', {
      'canvas': canvas,
      'device': trackpad ? 'trackpad' : 'touch',
      'gesture': trackpad
          ? 'trackpad'
          : singleTouch
          ? 'single-navigation'
          : 'multi-navigation',
      'size_px': [size.width, size.height],
      'pixel_ratio': pixelRatio,
      'view': _view(viewport),
      'contacts': _contacts(contacts),
      'objects': objectCount,
      'pages': pageCount,
    });
  }

  static List<Map<String, Object>> _contacts(Map<int, Offset> contacts) => [
    for (final entry in contacts.entries.take(10))
      {'id': entry.key, 'xy': _offset(entry.value)},
  ];

  void touch(
    int canvas, {
    required String phase,
    required int pointer,
    required int eventMicros,
    required Offset position,
    required Map<int, Offset> contacts,
  }) {
    if (!_enabled || !_active.contains(canvas)) return;
    assert(const ['down', 'move', 'up', 'cancel'].contains(phase));
    _add('touch', {
      'canvas': canvas,
      'phase': phase,
      'id': pointer,
      'event_us': eventMicros,
      'xy': _offset(position),
      'contacts': _contacts(contacts),
    });
  }

  void target(
    int canvas, {
    required Offset focalPoint,
    required Offset startFocalPoint,
    required double scaleFactor,
    required double rotationDelta,
    required ViewportSnapshot start,
  }) {
    if (!_enabled || !_active.contains(canvas)) return;
    _add('target', {
      'canvas': canvas,
      'focal': _offset(focalPoint),
      'start_focal': _offset(startFocalPoint),
      'scale_factor': scaleFactor,
      'rotation_delta': rotationDelta,
      'start_view': _view(start),
    });
  }

  void applied(int canvas, ViewportSnapshot view) {
    final last = _recentActivity[canvas];
    if (!_enabled ||
        (!_active.contains(canvas) &&
            (last == null || _nowMicros() - last > 300000))) {
      return;
    }
    _add('applied', {'canvas': canvas, 'view': _view(view)});
  }

  T operation<T>(
    int canvas,
    GestureAuditOperation operation, {
    required int Function() objectCount,
    required int samples,
    required T Function() run,
  }) {
    if (!_enabled) return run();
    final before = objectCount();
    final timer = Stopwatch()..start();
    bool success = false;
    try {
      final result = run();
      success = true;
      return result;
    } finally {
      timer.stop();
      _recentActivity[canvas] = _nowMicros();
      _add('operation', {
        'canvas': canvas,
        'operation': operation.name,
        'duration_us': timer.elapsedMicroseconds,
        'samples': samples,
        'objects_before': before,
        'objects_after': objectCount(),
        'completed': success,
      });
    }
  }

  /// Engine-wide timing, not attributed to the currently active gesture.
  /// Flutter may deliver a delayed batch after a gesture or even a clear.
  /// The raw engine time/number is retained to make that limitation explicit.
  void frame({
    required int buildMicros,
    required int rasterMicros,
    required int totalMicros,
    int? vsyncMicros,
    int? frameNumber,
  }) {
    if (!_enabled) return;
    if (frameNumber != null) {
      // Multiple canvases observe the same engine callback. Emit each once.
      if (frameNumber <= _lastFrameNumber) return;
      _lastFrameNumber = frameNumber;
    }
    _add('frame', {
      'scope': 'engine-global-delayed-batch',
      'build_us': buildMicros,
      'vsync_us': ?vsyncMicros,
      'frame_number': ?frameNumber,
      'raster_us': rasterMicros,
      'total_us': totalMicros,
    });
  }

  void end(int canvas, {required bool cancelled}) {
    if (!_active.remove(canvas)) return;
    _recentActivity[canvas] = _nowMicros();
    _add('end', {'canvas': canvas, 'cancelled': cancelled});
  }

  void detach(int canvas) {
    end(canvas, cancelled: true);
    _recentActivity.remove(canvas);
  }

  Uint8List exportBytes() => Uint8List.fromList(
    utf8.encode(
      jsonEncode({
        'schema': 'dongran.gesture-audit.v1',
        'platform': defaultTargetPlatform.name,
        'web': kIsWeb,
        'enabled': _enabled,
        'capacity': capacity,
        'dropped': _dropped,
        'units': {
          'xy': 'canvas-local logical pixels',
          'rotation': 'radians',
          't_us': 'monotonic receive time relative to recording epoch',
          'event_us': 'Flutter pointer timestamp, separate clock domain',
          'view': '[translation_x, translation_y, scale, rotation]',
          'frame': 'Flutter timings; may be unavailable in some web renderers',
          'scribbleIntent': 'CPU classification only',
          'scribbleErase': 'CPU executor only',
          'scribblePipeline':
              'CPU target query, classification, execution and fade preparation; '
              'includes nested operation times; excludes pixel presentation',
        },
        'privacy':
            'Local navigation coordinates, input lifecycle counts, erase counts and timing only. No note content, '
            'document/object/account IDs, titles, pen strokes or automatic upload. '
            'Temporary pointer/canvas numbers only. Ring buffer may start mid-gesture.',
        'events': _events.toList(growable: false),
      }),
    ),
  );
}

extension on Stopwatch {
  int elapsedMicrosecondsGetter() => elapsedMicroseconds;
}
