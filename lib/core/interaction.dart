import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart'
    show kPrimaryMouseButton, kSecondaryMouseButton, kMiddleMouseButton;

import 'viewport.dart';

enum InputTool { pen, eraser, lasso, move, magnifier, disabled }

enum InputDevice { stylus, touch, mouse }

enum GestureActionKind { begin, update, commit, cancel, tap, undo, redo }

enum FingerState {
  idle,
  singlePending,
  singleActive,
  multiPending,
  threeFingerPending,
  navigating,
}

/// Timestamps are monotonic elapsed microseconds, as provided by PointerEvent.
@immutable
class PointerSample {
  const PointerSample({
    required this.pointer,
    required this.position,
    required this.timeStamp,
    this.device = InputDevice.touch,
    this.pressure = 0.5,
    this.tilt = 0,
    this.orientation = 0,
    this.radius = 0,
    this.buttons = kPrimaryMouseButton,
  });
  final int pointer;
  final Offset position;
  final Duration timeStamp;
  final InputDevice device;
  final double pressure;
  final double tilt;
  final double orientation;
  final double radius;

  /// Flutter pointer button mask, captured on down for mouse arbitration.
  final int buttons;

  /// Reject replayed/late browser samples without discarding distinct points
  /// that share the platform's timestamp resolution. Compare per pointer only.
  bool isAfterOrDistinctFrom(PointerSample previous) {
    if (timeStamp < previous.timeStamp) return false;
    return timeStamp != previous.timeStamp ||
        position != previous.position ||
        pressure != previous.pressure ||
        tilt != previous.tilt ||
        orientation != previous.orientation ||
        radius != previous.radius;
  }

  PointerSample at(Offset position) => PointerSample(
    pointer: pointer,
    position: position,
    timeStamp: timeStamp,
    device: device,
    pressure: pressure,
    tilt: tilt,
    orientation: orientation,
    radius: radius,
    buttons: buttons,
  );

  PointerSample copyWith({
    Offset? position,
    Duration? timeStamp,
    double? pressure,
    double? orientation,
    int? buttons,
  }) => PointerSample(
    pointer: pointer,
    position: position ?? this.position,
    timeStamp: timeStamp ?? this.timeStamp,
    device: device,
    pressure: pressure ?? this.pressure,
    tilt: tilt,
    orientation: orientation ?? this.orientation,
    radius: radius,
    buttons: buttons ?? this.buttons,
  );
}

/// begin/update carry one new DOCUMENT-coordinate sample (O(1) per event).
/// commit carries the complete stroke once; cancel must rollback any preview.
/// Navigation is consumed by the coordinator and never enters document history.
@immutable
class GestureAction {
  const GestureAction({
    required this.kind,
    this.tool = InputTool.disabled,
    this.device = InputDevice.touch,
    this.samples = const [],
    this.delta = Offset.zero,
  });
  final GestureActionKind kind;
  final InputTool tool;
  final InputDevice device;
  final List<PointerSample> samples;
  final Offset delta;
  PointerSample? get sample => samples.isEmpty ? null : samples.last;
}

/// An absolute two-finger transform, relative to the current navigation pair.
/// A view may animate rotation while applying pan and scale immediately. The
/// coordinator still owns pointer arbitration and the unwrapped angular delta.
@immutable
class NavigationTransform {
  const NavigationTransform({
    required this.start,
    required this.startFocalPoint,
    required this.focalPoint,
    required this.scaleFactor,
    required this.rotationDelta,
  });

  final ViewportSnapshot start;
  final Offset startFocalPoint;
  final Offset focalPoint;
  final double scaleFactor;
  final double rotationDelta;
}

/// Owns only tool identity. Brush color/width/etc. remain unchanged in the UI.
class TemporaryEraserController extends ChangeNotifier {
  static const restoreDelay = Duration(milliseconds: 400);

  TemporaryEraserController({
    InputTool initialTool = InputTool.pen,
    this.enabled = true,
  }) : _preferredTool = initialTool,
       _lastNonEraserTool = initialTool == InputTool.eraser
           ? InputTool.pen
           : initialTool;

  InputTool _preferredTool;
  InputTool _lastNonEraserTool;
  bool _temporary = false;
  bool _activeStroke = false;
  bool _temporaryStroke = false;
  bool _pending = false;
  Timer? _restoreTimer;
  bool enabled;
  ValueChanged<InputTool>? onDoubleTapSwitch;

  InputTool get preferredTool => _preferredTool;
  InputTool get tool => _temporary ? InputTool.eraser : _preferredTool;
  bool get isTemporary => _temporary;
  bool get hasPendingDoubleTap => _pending;

  void select(InputTool tool) {
    _cancelRestore();
    _pending = false;
    _temporary = false;
    _preferredTool = tool;
    if (tool != InputTool.eraser) _lastNonEraserTool = tool;
    notifyListeners();
  }

  void doubleTap() {
    if (!enabled) return;
    if (_activeStroke) {
      _pending = !_pending;
    } else {
      _switchTool();
    }
  }

  void _switchTool() {
    _cancelRestore();
    if (tool == InputTool.eraser) {
      _temporary = false;
      _preferredTool = _lastNonEraserTool;
    } else {
      _lastNonEraserTool = _preferredTool;
      _temporary = true;
    }
    final switchedTool = tool;
    notifyListeners();
    onDoubleTapSwitch?.call(switchedTool);
  }

  InputTool beginStroke() {
    _cancelRestore();
    _activeStroke = true;
    _temporaryStroke = _temporary;
    return tool;
  }

  void endStroke() {
    _activeStroke = false;
    final restore = _temporaryStroke && _temporary;
    final pending = _pending;
    _temporaryStroke = false;
    _pending = false;
    if (pending) {
      _switchTool();
    } else if (restore) {
      // Brief lifts belong to the same erase session. Only restore once the
      // Pencil has stayed up for the full buffer after its most recent stroke.
      _restoreTimer = Timer(restoreDelay, () {
        _restoreTimer = null;
        _switchTool();
      });
    }
  }

  void cancel() {
    // Drop queued switches, but release a temporary eraser that was already
    // used. Canceling before its first stroke leaves it armed.
    final restore = _temporary && (_temporaryStroke || _restoreTimer != null);
    _cancelRestore();
    _pending = false;
    _temporaryStroke = false;
    endStroke();
    if (restore) _switchTool();
  }

  void _cancelRestore() {
    _restoreTimer?.cancel();
    _restoreTimer = null;
  }

  @override
  void dispose() {
    _cancelRestore();
    onDoubleTapSwitch = null;
    super.dispose();
  }
}

class _Contact {
  _Contact(this.first) : latest = first;
  final PointerSample first;
  PointerSample latest;
  double maxDistance = 0;
  void update(PointerSample sample) {
    latest = sample;
    maxDistance = math.max(
      maxDistance,
      (sample.position - first.position).distance,
    );
  }
}

/// One transaction owns one pointer sequence. A second finger cancels a
/// single-finger edit before viewport navigation starts. While a stylus is down,
/// touch navigation is frozen and touch pointers remain ignored until their up.
class InteractionCoordinator extends ChangeNotifier {
  InteractionCoordinator({
    required this.viewport,
    required this.onAction,
    this.isSelectedHit,
    InputTool pencilTool = InputTool.pen,
    TemporaryEraserController? temporaryEraser,
    this.fingerTool = InputTool.lasso,
    this.touchSlop = 4,
    this.tapSlop = 7,
    this.tapTimeout = const Duration(milliseconds: 280),
    this.palmRadius = 28,
    this.twoFingerUndoEnabled = true,
    this.threeFingerRedoEnabled = true,
  }) : _ownsTemporaryEraser = temporaryEraser == null,
       temporaryEraser =
           temporaryEraser ??
           TemporaryEraserController(initialTool: pencilTool) {
    this.temporaryEraser.addListener(notifyListeners);
  }

  final ViewportController viewport;
  final void Function(GestureAction action) onAction;
  bool Function(Offset documentPoint)? isSelectedHit;

  /// Optional presentation hooks. Without them, navigation updates the
  /// viewport directly as before. A start also fires when the active pair is
  /// replaced or its geometry is rebased; an end fires once when the entire
  /// multi-touch sequence ends.
  VoidCallback? onNavigationStart;
  ValueChanged<NavigationTransform>? onNavigationUpdate;
  ValueChanged<bool>? onNavigationEnd;

  /// Multiple views of the same document may share one Pencil tool state.
  /// The coordinator that creates this controller owns its disposal;
  /// injected controllers stay alive when a fine-writing view is removed.
  final TemporaryEraserController temporaryEraser;
  final bool _ownsTemporaryEraser;
  InputTool fingerTool;
  final double touchSlop;
  final double tapSlop;
  final Duration tapTimeout;
  final double palmRadius;
  bool twoFingerUndoEnabled;
  bool threeFingerRedoEnabled;

  final Map<int, _Contact> _fingers = {};
  final Set<int> _ignored = {};
  final List<PointerSample> _path = [];
  PointerSample? _pencil;
  Duration? _pencilStartedAt;
  double _pencilMaxDistance = 0;
  InputTool _activeTool = InputTool.disabled;
  FingerState _fingerState = FingerState.idle;
  bool _singleEditing = false;
  bool _singlePan = false;
  bool _multiSession = false;
  bool _tapEligible = true;
  bool _didNavigate = false;
  bool _fingerReleased = false;
  int _maxFingerCount = 0;
  Duration _sessionStart = Duration.zero;
  ViewportSnapshot? _viewStart;
  Offset _focalStart = Offset.zero;
  double _distanceStart = 1;
  double? _pinchDistanceStart;
  Offset _panIntentA = Offset.zero;
  Offset _panIntentB = Offset.zero;
  double _panIntentDistance = 1;
  bool _panIntentEstablished = false;
  Duration _panIntentAt = Duration.zero;
  Duration? _pinchCandidateAt;
  double _angleStart = 0;
  double _unwrappedRotation = 0;
  double _lastAngle = 0;
  static const _minimumNavigationSpan = 8.0;
  static const _resumeNavigationSpan = 12.0;
  bool _degenerateNavigation = false;
  Offset _navigationFocal = Offset.zero;
  List<int> _navigationPair = [];

  InputTool get pencilTool => temporaryEraser.tool;

  /// Mouse overrides are local to this contact, never persisted as tools.
  InputTool toolFor(PointerSample sample) => sample.device == InputDevice.touch
      ? fingerTool
      : sample.device == InputDevice.mouse &&
            sample.buttons == kMiddleMouseButton
      ? InputTool.move
      : sample.device == InputDevice.mouse &&
            sample.buttons == kSecondaryMouseButton
      ? InputTool.lasso
      : pencilTool;

  FingerState get fingerState => _fingerState;
  bool get hasActiveTransaction => _pencil != null || _singleEditing;
  bool get isPencilDown => _pencil != null;
  bool ownsPointer(int pointer) =>
      !_ignored.contains(pointer) &&
      (_pencil?.pointer == pointer || _fingers.containsKey(pointer));

  /// Read-only diagnostics: distinguishes pure touch viewport navigation from
  /// writing or moving selected objects, whose paths must not be audited.
  bool get isSingleTouchNavigation =>
      !_multiSession &&
      _fingers.length == 1 &&
      (_singlePan || _activeTool == InputTool.magnifier);

  void selectPencilTool(InputTool tool) => temporaryEraser.select(tool);

  void selectFingerTool(InputTool tool) =>
      _dispatch(() => _selectFingerTool(tool));

  void _selectFingerTool(InputTool tool) {
    if (_fingers.isNotEmpty) {
      _cancelSingle();
      _ignored.addAll(_fingers.keys);
      _resetFingers();
    }
    fingerTool = tool;
    notifyListeners();
  }

  void pencilDoubleTap() => temporaryEraser.doubleTap();

  bool _usesTemporaryEraser(PointerSample sample) =>
      sample.device != InputDevice.mouse ||
      sample.buttons == kPrimaryMouseButton;

  bool _valid(PointerSample sample) =>
      sample.position.dx.isFinite && sample.position.dy.isFinite;

  PointerSample _document(PointerSample sample) => sample.copyWith(
    position: viewport.screenToDocument(sample.position),
    orientation: sample.orientation - viewport.rotation,
  );

  int _dispatchDepth = 0;

  void _dispatch(void Function() action) {
    _dispatchDepth++;
    try {
      action();
    } catch (_) {
      if (_dispatchDepth == 1) _recoverInputAfterFailure();
      rethrow;
    } finally {
      _dispatchDepth--;
    }
  }

  void _recoverInputAfterFailure() {
    final pencil = _pencil;
    final device = pencil?.device ?? InputDevice.touch;
    final wasNavigation = _multiSession;
    _ignored.addAll(_fingers.keys);
    if (pencil != null) _ignored.add(pencil.pointer);
    _pencil = null;
    _pencilStartedAt = null;
    _resetFingers(notifyNavigation: false);
    // Reset ownership before invoking cleanup callbacks: even a second failure
    // must not strand the device. Cancellation rolls back only a live editor
    // transaction, never a previously committed stroke.
    try {
      if (pencil != null && _usesTemporaryEraser(pencil)) {
        temporaryEraser.cancel();
      }
    } catch (_) {
      // Preserve the original processing exception.
    }
    try {
      _emit(GestureActionKind.cancel, device);
    } catch (_) {
      // The original callback error remains the one reported to the caller.
    }
    if (wasNavigation) {
      try {
        onNavigationEnd?.call(true);
      } catch (_) {
        // Ownership has already been reset regardless of UI cleanup failure.
      }
    }
    notifyListeners();
  }

  void handleDown(PointerSample sample, {bool dragSelection = false}) =>
      _dispatch(() => _handleDown(sample, dragSelection: dragSelection));
  void handleMove(PointerSample sample) => _dispatch(() => _handleMove(sample));
  void handleUp(
    PointerSample sample, {
    List<PointerSample>? completeStylusSamples,
  }) => _dispatch(() {
    if (completeStylusSamples != null) {
      if (_pencil?.pointer != sample.pointer ||
          sample.device != InputDevice.stylus ||
          _activeTool != InputTool.pen ||
          _singlePan ||
          isStaleTerminal(sample.pointer, sample.timeStamp)) {
        return;
      }
      if (completeStylusSamples.isEmpty) {
        throw ArgumentError('完整触控笔采样不能为空');
      }
      PointerSample? previous;
      for (final point in completeStylusSamples) {
        if (!_valid(point) ||
            !point.pressure.isFinite ||
            point.pressure < 0 ||
            point.pressure > 1 ||
            !point.tilt.isFinite ||
            !point.orientation.isFinite ||
            point.timeStamp.isNegative ||
            point.pointer != sample.pointer ||
            point.device != InputDevice.stylus ||
            point.timeStamp >
                sample.timeStamp + const Duration(microseconds: 1) ||
            (previous != null && point.timeStamp < previous.timeStamp)) {
          throw ArgumentError('完整触控笔采样不属于当前笔画');
        }
        previous = point;
      }
      // Historical points precede the latest Flutter move. Replace the final
      // authoritative path atomically, rather than feeding them through the
      // stale-move filter or appending duplicated main-event samples.
      _path
        ..clear()
        ..addAll(completeStylusSamples.map(_document));
      // A Flutter up may carry a different position or zero pressure. Never
      // append that proxy endpoint to a sealed native stroke.
      _handleUp(completeStylusSamples.last);
      return;
    }
    _handleUp(sample);
  });

  void _handleDown(PointerSample sample, {required bool dragSelection}) {
    if (!_valid(sample)) return;
    // Pointer IDs may be reused after a system cancellation/background event.
    // A fresh down always begins a fresh lifecycle for that ID.
    _ignored.remove(sample.pointer);
    if (sample.device != InputDevice.touch) {
      if (_pencil != null) {
        if (_pencil!.pointer != sample.pointer) {
          _ignored.add(sample.pointer);
          return;
        }
        // A duplicate down must never mark the owning pointer ignored: doing
        // so makes its up return early and strands the previous stroke. An
        // stale or indistinguishable replay is inert; a newer/distinct down
        // starts a separate path. Equal-time distinct locations are possible
        // with coarse browser clocks and must not be discarded as duplicates.
        if (sample.timeStamp < _pencil!.timeStamp ||
            !sample.isAfterOrDistinctFrom(_pencil!)) {
          return;
        }
        _cancelAll();
        _ignored.remove(sample.pointer);
      }
      _cancelSingle();
      _ignored.addAll(_fingers.keys);
      _resetFingers();
      _pencil = sample;
      _pencilStartedAt = sample.timeStamp;
      _pencilMaxDistance = 0;
      if (_usesTemporaryEraser(sample)) temporaryEraser.beginStroke();
      _activeTool = toolFor(sample);
      if (dragSelection && !temporaryEraser.isTemporary) {
        // A selection transform owns this contact, not the chosen Pencil tool.
        // Double taps queued during the transform still apply on release.
        _activeTool = InputTool.move;
      }
      _path
        ..clear()
        ..add(_document(sample));
      _viewStart = viewport.snapshot;
      _focalStart = sample.position;
      _singlePan =
          (sample.device == InputDevice.mouse &&
              sample.buttons == kMiddleMouseButton) ||
          (_activeTool == InputTool.move &&
              !(isSelectedHit?.call(_path.first.position) ?? false));
      if (_isEditingTool(_activeTool) && !_singlePan) {
        _emit(GestureActionKind.begin, sample.device, samples: [_path.first]);
      }
      notifyListeners();
      return;
    }
    if (_pencil != null || sample.radius >= palmRadius) {
      _ignored.add(sample.pointer);
      return;
    }
    if (_fingers.containsKey(sample.pointer)) return;
    if (_fingers.isEmpty) {
      _sessionStart = sample.timeStamp;
      _maxFingerCount = 1;
      _multiSession = false;
      _tapEligible = true;
      _didNavigate = false;
      _fingerReleased = false;
      _fingerState = FingerState.singlePending;
      _activeTool = fingerTool;
      _path
        ..clear()
        ..add(_document(sample));
      _viewStart = viewport.snapshot;
      _focalStart = sample.position;
      _singlePan =
          _activeTool == InputTool.move &&
          !(isSelectedHit?.call(_path.first.position) ?? false);
    }
    if (_multiSession && _fingerReleased) _tapEligible = false;
    _fingers[sample.pointer] = _Contact(sample);
    // Erasers act on contact, not only after exceeding drawing touch slop.
    // Keep the mutation transactional so a second finger or cancellation can
    // restore it before viewport navigation takes over.
    if (_fingers.length == 1 &&
        !_multiSession &&
        _activeTool == InputTool.eraser) {
      _singleEditing = true;
      _fingerState = FingerState.singleActive;
      _emit(GestureActionKind.begin, sample.device, samples: [_path.first]);
    }
    _maxFingerCount = math.max(_maxFingerCount, _fingers.length);
    if (_fingers.length == 2 && !_multiSession) {
      // Erasers begin a reversible preview on contact. A stationary preview
      // must not consume a two-/three-finger tap; an actual drag still does.
      final hadSingleEdit =
          _singleEditing &&
          (_activeTool != InputTool.eraser ||
              _fingers.values.any((c) => c.maxDistance > touchSlop));
      _cancelSingle();
      _multiSession = true;
      if (hadSingleEdit ||
          _fingers.values.any((c) => c.maxDistance > tapSlop)) {
        _tapEligible = false;
      }
      _fingerState = FingerState.multiPending;
      _rebaseNavigation();
    } else if (_fingers.length == 3 && !_didNavigate) {
      _fingerState = FingerState.threeFingerPending;
    } else if (_fingers.length > 3) {
      _tapEligible = false;
    }
    notifyListeners();
  }

  bool _isEditingTool(InputTool tool) =>
      tool == InputTool.pen ||
      tool == InputTool.eraser ||
      tool == InputTool.lasso ||
      tool == InputTool.move;

  void _handleMove(PointerSample sample) {
    if (!_valid(sample) || _ignored.contains(sample.pointer)) return;
    if (_pencil?.pointer == sample.pointer) {
      final last = _pencil!;
      if (!sample.isAfterOrDistinctFrom(last)) return;
      _pencil = sample.copyWith(buttons: last.buttons);
      _pencilMaxDistance = math.max(
        _pencilMaxDistance,
        (sample.position - _focalStart).distance,
      );
      if (_singlePan) {
        viewport.pan(sample.position - last.position);
      } else if (_activeTool == InputTool.magnifier) {
        viewport.magnifyFrom(
          _viewStart!,
          _focalStart,
          sample.position.dy - _focalStart.dy,
        );
      } else if (_isEditingTool(_activeTool)) {
        final point = _document(sample);
        final delta = point.position - _path.last.position;
        _path.add(point);
        _emit(
          GestureActionKind.update,
          sample.device,
          samples: [point],
          delta: delta,
        );
      }
      return;
    }
    final contact = _fingers[sample.pointer];
    if (contact == null || !sample.isAfterOrDistinctFrom(contact.latest)) {
      return;
    }
    contact.update(sample);
    if (contact.maxDistance > tapSlop) _tapEligible = false;
    if (_multiSession) {
      if (_fingers.length >= 2) _updateNavigation();
      return;
    }
    if (contact.maxDistance <= touchSlop &&
        !_singleEditing &&
        !_singlePan &&
        _activeTool != InputTool.magnifier) {
      return;
    }
    if (_singlePan) {
      viewport.setTransform(
        translation: _viewStart!.translation + sample.position - _focalStart,
      );
      _fingerState = FingerState.singleActive;
    } else if (_activeTool == InputTool.magnifier) {
      viewport.magnifyFrom(
        _viewStart!,
        _focalStart,
        sample.position.dy - _focalStart.dy,
      );
      _fingerState = FingerState.singleActive;
    } else if (_isEditingTool(_activeTool)) {
      if (!_singleEditing) {
        _singleEditing = true;
        _fingerState = FingerState.singleActive;
        _emit(GestureActionKind.begin, sample.device, samples: [_path.first]);
      }
      final point = _document(sample);
      final delta = point.position - _path.last.position;
      _path.add(point);
      _emit(
        GestureActionKind.update,
        sample.device,
        samples: [point],
        delta: delta,
      );
    }
  }

  void _rebaseNavigation({Offset? focalStart}) {
    if (_fingers.length < 2) return;
    _navigationPair = _fingers.keys.take(2).toList();
    final a = _fingers[_navigationPair[0]]!.latest.position;
    final b = _fingers[_navigationPair[1]]!.latest.position;
    _navigationFocal = (a + b) / 2;
    _focalStart = focalStart ?? _navigationFocal;
    final distance = (b - a).distance;
    _degenerateNavigation = distance < _minimumNavigationSpan;
    _distanceStart = math.max(_minimumNavigationSpan, distance);
    _pinchDistanceStart = null;
    _panIntentA = a;
    _panIntentB = b;
    _panIntentDistance = _distanceStart;
    _panIntentEstablished = false;
    _pinchCandidateAt = null;
    _panIntentAt = _fingers[_navigationPair[1]]!.latest.timeStamp;
    _angleStart = _degenerateNavigation
        ? 0
        : math.atan2(b.dy - a.dy, b.dx - a.dx);
    _lastAngle = _angleStart;
    _unwrappedRotation = 0;
    _viewStart = viewport.snapshot;
    viewport.beginGesture();
    onNavigationStart?.call();
  }

  void _updateNavigation() {
    if (_navigationPair.any((id) => !_fingers.containsKey(id))) {
      _rebaseNavigation();
      return;
    }
    final a = _fingers[_navigationPair[0]]!.latest.position;
    final b = _fingers[_navigationPair[1]]!.latest.position;
    final focal = (a + b) / 2;
    final previousFocal = _navigationFocal;
    _navigationFocal = focal;
    final distance = (b - a).distance;
    if (!_degenerateNavigation && distance < _minimumNavigationSpan) {
      // A collapsed vector has no reliable angle or scale. Freeze the visible
      // transform, including any presentation animation, but retain center pan.
      _rebaseNavigation(focalStart: previousFocal);
    }
    if (_degenerateNavigation) {
      _publishNavigation(focal, 1, 0);
      if (distance >= _resumeNavigationSpan) {
        // Crossing fingers must not contribute a half turn or reuse the tiny
        // pinch denominator. Resume from what is displayed after the pan.
        _rebaseNavigation();
      }
      return;
    }
    final angle = math.atan2(b.dy - a.dy, b.dx - a.dx);
    var delta = angle - _lastAngle;
    while (delta > math.pi) {
      delta -= 2 * math.pi;
    }
    while (delta < -math.pi) {
      delta += 2 * math.pi;
    }
    _unwrappedRotation += delta;
    _lastAngle = angle;
    // Finger events arrive separately. Do not interpret the temporary span
    // change between two same-direction moves as a pinch. Once both fingers
    // have translated together, move the intent reference along with them.
    final da = a - _panIntentA, db = b - _panIntentB;
    final common = (da + db) / 2;
    final spanChange = distance - _panIntentDistance;
    final latestTime =
        _fingers[_navigationPair[0]]!.latest.timeStamp >
            _fingers[_navigationPair[1]]!.latest.timeStamp
        ? _fingers[_navigationPair[0]]!.latest.timeStamp
        : _fingers[_navigationPair[1]]!.latest.timeStamp;
    if (_pinchDistanceStart == null) {
      final translating =
          da.distance > 2 &&
          db.distance > 2 &&
          da.dx * db.dx + da.dy * db.dy > 0 &&
          common.distance > spanChange.abs();
      if (translating) {
        _panIntentA = a;
        _panIntentB = b;
        _panIntentDistance = distance;
        _panIntentEstablished = true;
        _panIntentAt = latestTime;
        _pinchCandidateAt = null;
      } else {
        final paired = da.distance > 2 && db.distance > 2;
        final canChangeIntent =
            !_panIntentEstablished ||
            paired ||
            latestTime - _panIntentAt >= const Duration(milliseconds: 48);
        final slop = _panIntentEstablished
            ? math.max(12.0, _panIntentDistance * .08)
            : math.max(8.0, _panIntentDistance * .05);
        if (spanChange.abs() > slop) {
          _pinchCandidateAt ??= latestTime;
        } else {
          _pinchCandidateAt = null;
        }
        // A lone finger's first event is ambiguous even for a fast pan.
        // Confirm opposing paired motion immediately, or a sustained span
        // change when the other finger is intentionally held still.
        final confirmed =
            paired ||
            (_pinchCandidateAt != null &&
                latestTime - _pinchCandidateAt! >=
                    const Duration(milliseconds: 24));
        if (canChangeIntent && confirmed && spanChange.abs() > slop) {
          // Consume only the intent dead zone, keeping the first pinch frame
          // continuous with the preceding pan instead of jumping by 5%.
          _pinchDistanceStart = _panIntentDistance + spanChange.sign * slop;
        }
      }
    }
    final ratio = _pinchDistanceStart == null
        ? 1.0
        : distance / _pinchDistanceStart!;
    _publishNavigation(focal, ratio, _unwrappedRotation);
  }

  void _publishNavigation(Offset focal, double ratio, double rotation) {
    final moved =
        (focal - _focalStart).distance > touchSlop ||
        (ratio - 1).abs() > 0.035 ||
        rotation.abs() > math.pi / 60 ||
        !_tapEligible;
    if (!_didNavigate && !moved) return;
    _didNavigate = true;
    _tapEligible = false;
    _fingerState = FingerState.navigating;
    final transform = NavigationTransform(
      start: _viewStart!,
      startFocalPoint: _focalStart,
      focalPoint: focal,
      scaleFactor: ratio,
      rotationDelta: rotation,
    );
    final update = onNavigationUpdate;
    if (update != null) {
      update(transform);
    } else {
      viewport.transformFrom(
        transform.start,
        startFocalPoint: transform.startFocalPoint,
        focalPoint: transform.focalPoint,
        scaleFactor: transform.scaleFactor,
        rotationDelta: transform.rotationDelta,
      );
    }
  }

  bool isStaleTerminal(int pointer, Duration timeStamp) {
    final start = _pencil?.pointer == pointer
        ? _pencilStartedAt
        : _fingers[pointer]?.first.timeStamp;
    return start != null && timeStamp < start;
  }

  void _handleUp(PointerSample sample) {
    if (isStaleTerminal(sample.pointer, sample.timeStamp)) return;
    if (_ignored.remove(sample.pointer)) return;
    if (_pencil?.pointer == sample.pointer) {
      final usesTemporaryEraser = _usesTemporaryEraser(_pencil!);
      try {
        if (_isEditingTool(_activeTool) && !_singlePan) {
          if (_valid(sample) &&
              sample.timeStamp >= _path.last.timeStamp &&
              _path.last.position != _document(sample).position) {
            handleMove(sample);
          } else if (_valid(sample) &&
              sample.timeStamp > _path.last.timeStamp) {
            // A stationary lift still carries the hold duration and final
            // pressure. Preserve it without emitting a duplicate preview update.
            _path.add(_path.last.copyWith(timeStamp: sample.timeStamp));
          }
          _emit(
            GestureActionKind.commit,
            sample.device,
            samples: List.unmodifiable(_path),
          );
        } else if (!(_pencil!.device == InputDevice.mouse &&
                _pencil!.buttons == kMiddleMouseButton) &&
            _valid(sample) &&
            sample.timeStamp >= _pencil!.timeStamp &&
            sample.timeStamp - _pencilStartedAt! <= tapTimeout &&
            math.max(
                  _pencilMaxDistance,
                  (sample.position - _focalStart).distance,
                ) <=
                tapSlop) {
          // Navigation/disabled tools still deliver a true single click for
          // selection dismissal, without turning a pan into an edit.
          _emit(
            GestureActionKind.tap,
            sample.device,
            samples: [_document(sample)],
          );
        }
      } finally {
        // A failing commit must not leave the released stylus owning input.
        // Preserve the error and existing document; only reset input state.
        _pencil = null;
        _pencilStartedAt = null;
        _path.clear();
        _singlePan = false;
        if (usesTemporaryEraser) temporaryEraser.endStroke();
        notifyListeners();
      }
      return;
    }
    final contact = _fingers[sample.pointer];
    if (contact == null) return;
    if (!_valid(sample) || sample.timeStamp < contact.latest.timeStamp) {
      sample = contact.latest;
    }
    final fresh =
        _valid(sample) && sample.timeStamp >= contact.latest.timeStamp;
    if (fresh && contact.latest.position != sample.position) {
      handleMove(sample);
    }
    if (fresh) {
      contact.update(sample);
      if (contact.maxDistance > tapSlop) _tapEligible = false;
    }
    if (!_multiSession) {
      if (_singleEditing) {
        if (fresh && _path.last.position != _document(sample).position) {
          handleMove(sample);
        } else if (fresh && sample.timeStamp > _path.last.timeStamp) {
          _path.add(_path.last.copyWith(timeStamp: sample.timeStamp));
        }
        _emit(
          GestureActionKind.commit,
          sample.device,
          samples: List.unmodifiable(_path),
        );
      } else if (_tapEligible &&
          sample.timeStamp - _sessionStart <= tapTimeout) {
        if (_activeTool == InputTool.pen || _activeTool == InputTool.eraser) {
          _emit(GestureActionKind.begin, sample.device, samples: [_path.first]);
          _emit(
            GestureActionKind.commit,
            sample.device,
            samples: List.unmodifiable(_path),
          );
        } else {
          _emit(
            GestureActionKind.tap,
            sample.device,
            samples: [_document(sample)],
          );
        }
      }
    }
    _fingers.remove(sample.pointer);
    if (_multiSession) _fingerReleased = true;
    if (_fingers.isEmpty) {
      if (_multiSession &&
          _tapEligible &&
          !_didNavigate &&
          sample.timeStamp - _sessionStart <= tapTimeout) {
        if (_maxFingerCount == 2 && twoFingerUndoEnabled) {
          onAction(const GestureAction(kind: GestureActionKind.undo));
        } else if (_maxFingerCount == 3 && threeFingerRedoEnabled) {
          onAction(const GestureAction(kind: GestureActionKind.redo));
        }
      }
      _resetFingers(cancelled: false);
    } else if (_multiSession &&
        _fingers.length >= 2 &&
        _navigationPair.contains(sample.pointer)) {
      _rebaseNavigation();
    }
    notifyListeners();
  }

  /// A system cancellation aborts the whole gesture, so remaining fingers
  /// cannot become a new single edit or a second undo/redo candidate.
  void handleCancel(int pointer, {Duration? timeStamp}) {
    if (timeStamp != null && isStaleTerminal(pointer, timeStamp)) return;
    if (_ignored.remove(pointer)) return;
    if (_pencil?.pointer == pointer || _fingers.containsKey(pointer)) {
      cancelAll();
    }
  }

  void cancelAll() => _dispatch(_cancelAll);

  void _cancelAll() {
    final pencil = _pencil;
    try {
      if (pencil != null && _isEditingTool(_activeTool) && !_singlePan) {
        _emit(GestureActionKind.cancel, pencil.device);
      }
      _cancelSingle();
    } finally {
      _pencil = null;
      _pencilStartedAt = null;
      _ignored.addAll(_fingers.keys);
      _resetFingers();
      _path.clear();
      if (pencil != null && _usesTemporaryEraser(pencil)) {
        temporaryEraser.cancel();
      }
      notifyListeners();
    }
  }

  /// Call before toolbar/keyboard undo to abort an unfinished transaction.
  void requestUndo() {
    cancelAll();
    onAction(const GestureAction(kind: GestureActionKind.undo));
  }

  void requestRedo() {
    cancelAll();
    onAction(const GestureAction(kind: GestureActionKind.redo));
  }

  void _cancelSingle() {
    if (_singleEditing) _emit(GestureActionKind.cancel, InputDevice.touch);
    _singleEditing = false;
  }

  void _resetFingers({bool cancelled = true, bool notifyNavigation = true}) {
    final wasMultiSession = _multiSession;
    _fingers.clear();
    _singleEditing = false;
    _singlePan = false;
    _multiSession = false;
    _fingerState = FingerState.idle;
    _navigationPair = [];
    _degenerateNavigation = false;
    _navigationFocal = Offset.zero;
    _maxFingerCount = 0;
    _path.clear();
    if (wasMultiSession && notifyNavigation) onNavigationEnd?.call(cancelled);
  }

  void _emit(
    GestureActionKind kind,
    InputDevice device, {
    List<PointerSample> samples = const [],
    Offset delta = Offset.zero,
  }) => onAction(
    GestureAction(
      kind: kind,
      tool: _activeTool,
      device: device,
      samples: samples,
      delta: delta,
    ),
  );

  @override
  void dispose() {
    temporaryEraser.removeListener(notifyListeners);
    if (_ownsTemporaryEraser) temporaryEraser.dispose();
    super.dispose();
  }
}
