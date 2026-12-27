import 'package:flutter/foundation.dart' show kIsWeb, listEquals, setEquals;

import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui' show FramePhase, Picture;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/semantics.dart';

import '../core/adaptive_eraser.dart';
import '../core/continuous_layout.dart';
import '../core/continuous_ink_preview.dart';
import '../core/editor_controller.dart';
import '../core/geometry.dart' hide rotateOffset;
import '../core/gesture_audit.dart';
import '../core/ink.dart';
import '../core/interaction.dart';
import '../core/models.dart';
import '../core/paper_appearance.dart';
import '../core/scribble.dart';
import '../core/scribble_contact.dart';
import '../core/scribble_repeat.dart';
import '../core/feature_defaults.dart';
import '../core/shape_recognition.dart';
import '../core/viewport.dart';
import '../core/image_placement.dart';
import '../core/pdf_display_resolution.dart';
import '../core/image_display_resolution.dart';
import '../data/media_service.dart';
import '../data/note_search.dart';
import 'search_highlight.dart';
import '../platform/browser_wheel_zoom.dart';
import '../platform/browser_pen_input.dart';
import '../platform/pencil_samples.dart';
import 'common.dart';
import 'eraser_cursor.dart';
import 'note_painter.dart';
import 'scribble_fade.dart';
import 'static_paper_paint.dart';
import 'retained_paper_paint.dart';
import 'ink_raster_cache.dart';
import '../platform/live_paint_layer.dart';
import 'selection_frame.dart';
import 'selection_move_snap.dart';
import 'lasso_magnifier.dart';

class NoteCanvas extends StatefulWidget {
  const NoteCanvas({
    super.key,
    required this.editor,
    required this.media,
    required this.viewport,
    required this.coordinator,
    required this.brush,
    required this.settings,
    required this.recognizer,
    this.focusDocument,
    this.canSeparateInk,
    this.beforeInput,
    this.magnifierObstacles,
    this.searchHit,
    this.transparentBackdrop = false,
    this.controlOpacity = kAlwaysCompleteAnimation,
  });
  final EditorController editor;
  final MediaService media;
  final ViewportController viewport;
  final InteractionCoordinator coordinator;
  final BrushPreset brush;
  final Map<String, dynamic> settings;
  final ScribbleEraseRecognizer? recognizer;
  final Offset? focusDocument;
  final bool Function(Rect globalInkBounds)? canSeparateInk;
  final VoidCallback? beforeInput;
  final Iterable<Rect> Function()? magnifierObstacles;
  final NoteSearchHit? searchHit;
  final bool transparentBackdrop;
  final Animation<double> controlOpacity;
  @override
  State<NoteCanvas> createState() => NoteCanvasState();
}

class NoteCanvasState extends State<NoteCanvas> with TickerProviderStateMixin {
  static const _shapeHoldTolerance = 20.0;
  static const _paperShadow = BoxShadow(
    color: Color(0x19000000),
    blurRadius: 18,
    offset: Offset(0, 6),
  );
  final _wheelTargetKey = GlobalKey();
  late final VoidCallback _removeBrowserWheelZoom;
  final _browserPenInput = BrowserPenInput();
  // A main canvas and fine-writing window can show the same document. Input
  // ownership spans those views so a palm outside the fine window stays inert.
  static final Map<EditorController, Set<NoteCanvasState>> _canvases = {};

  static Future<void> settleEditorInput(EditorController editor) async {
    for (final canvas in List<NoteCanvasState>.of(
      _canvases[editor] ?? const {},
    )) {
      await canvas.settleInput();
    }
  }

  static bool hasPendingEditorInput(EditorController editor) =>
      _canvases[editor]?.any((canvas) => canvas.hasPendingPencilInput) ?? false;

  final InkRenderCache _cache = InkRenderCache();
  Set<String>? _retainedInkPages;
  final GestureAudit _audit = GestureAudit.instance;
  late final int _auditCanvas = _audit.createCanvas();
  final Map<int, Offset> _auditTouches = {};
  bool _auditTrackpad = false;

  void _auditFrame(List<FrameTiming> frames) {
    if (!_audit.enabled) return;
    for (final frame in frames) {
      _audit.frame(
        buildMicros: frame.buildDuration.inMicroseconds,
        rasterMicros: frame.rasterDuration.inMicroseconds,
        totalMicros: frame.totalSpan.inMicroseconds,
        vsyncMicros: frame.timestampInMicroseconds(FramePhase.vsyncStart),
        frameNumber: frame.frameNumber,
      );
    }
  }

  void _auditTouch(PointerEvent event, String phase) {
    if (event.kind != PointerDeviceKind.touch) return;
    final ending = phase == 'up' || phase == 'cancel';
    if (_audit.enabled &&
        !_blockedPointers.contains(event.pointer) &&
        !coordinator.isPencilDown &&
        event.radiusMajor < coordinator.palmRadius) {
      _auditTouches[event.pointer] = event.localPosition;
      _audit.touch(
        _auditCanvas,
        phase: phase,
        pointer: event.pointer,
        eventMicros: event.timeStamp.inMicroseconds,
        position: event.localPosition,
        contacts: _auditTouches,
      );
    }
    if (ending || !_audit.enabled) _auditTouches.remove(event.pointer);
  }

  final _Preview _preview = _Preview();
  final _lassoMagnifierPosition = ValueNotifier<Offset?>(null);
  late final AnimationController _scribbleFade;
  late final Animation<double> _scribbleOpacity;
  Map<String, ScribbleFadePatch> _scribblePatches = const {};
  final _scribblePictures = <String, Picture>{};
  final _paperKeys = <String, GlobalKey<RetainedPaperPaintState>>{};
  final _pencilSamples = const PencilSampleBridge();
  _PencilCapture? _pencilCapture;
  Future<void>? _pendingPencilRead;
  final _pendingPointerCallbacks = Queue<VoidCallback>();
  int _queuedPencilDoubleTaps = 0;
  int _pencilReadGeneration = 0;
  bool _forceObservedInk = false, _usingCompletePencilHistory = false;

  /// Completed physical strokes must settle before save/export/route changes.
  /// This does not wait for a Pencil that is still physically touching down.
  Future<void> settleInput() async {
    while (_pendingPencilRead != null) {
      final pending = _pendingPencilRead!;
      await pending;
    }
  }

  bool get hasPendingPencilInput => _pendingPencilRead != null;

  void handlePencilDoubleTap() {
    if (!hasPendingPencilInput) {
      coordinator.pencilDoubleTap();
      return;
    }
    // The coordinator still owns the stroke whose native samples are loading.
    // Deliver the tap in event order, after any already queued physical down.
    _queuedPencilDoubleTaps++;
    _pendingPointerCallbacks.add(() {
      _queuedPencilDoubleTaps--;
      coordinator.pencilDoubleTap();
    });
  }

  void _routePointer(VoidCallback callback) {
    if (_pendingPencilRead != null) {
      _pendingPointerCallbacks.add(callback);
    } else {
      callback();
    }
  }

  _PencilCapture _claimPencil(PointerDownEvent event) {
    final renderBox = context.findRenderObject()! as RenderBox;
    final inverseTransform = renderBox.getTransformTo(null)..invert();
    final dpr = View.of(context).devicePixelRatio;
    final capturedViewport = viewport.snapshot;
    Offset toDocument(Offset physical) => capturedViewport.screenToDocument(
      MatrixUtils.transformPoint(inverseTransform, physical / dpr),
    );
    final capture = _PencilCapture(
      toDocument: toDocument,
      pointer: event.pointer,
      rotation: capturedViewport.rotation,
      view: capturedViewport,
      toCurrentScreen: (physical) =>
          viewport.documentToScreen(toDocument(physical)),
    );
    capture.claim = _pencilSamples
        .claim(device: event.device, downMicros: event.timeStamp.inMicroseconds)
        .catchError((Object error) {
          capture.error = error;
          return null;
        });
    return capture;
  }

  // At most one native read in flight per physical stroke. A burst of Flutter
  // moves requests one catch-up read, not a queue of platform messages.
  void _requestLiveInk(_PencilCapture capture) {
    if (capture.discarded ||
        capture.history != null ||
        capture.liveUnavailable) {
      return;
    }
    capture.needsPreview = true;
    if (capture.readingPreview) return;
    capture.readingPreview = true;
    unawaited(() async {
      try {
        final claim = await capture.claim;
        if (claim == null || !claim.liveSamples) {
          capture.liveUnavailable = true;
          return;
        }
        while (capture.needsPreview &&
            !capture.discarded &&
            capture.history == null) {
          capture.needsPreview = false;
          final chunk = await _pencilSamples.preview(
            claim,
            capture.live.length,
          );
          if (!mounted || capture.discarded) return;
          final bytes = chunk.samples;
          for (var i = 0; i < bytes.length; i += 6) {
            final pt = capture.toDocument(Offset(bytes[i], bytes[i + 1]));
            capture.live.add(
              InkPoint(
                pt.dx,
                pt.dy,
                time: bytes[i + 2] / 1000,
                pressure: bytes[i + 3],
                tilt: bytes[i + 4],
                orientation: bytes[i + 5] - capture.rotation,
              ),
            );
          }
          if (identical(capture, _pencilCapture)) {
            _preview.syncNative(capture.live, _pageOffset);
          } else {
            for (final stroke in _waitingInk.strokes) {
              if (identical(stroke.capture, capture)) {
                stroke.preview.syncNative(capture.live, stroke.origin);
                _waitingInk.repaint();
                break;
              }
            }
          }
          if (chunk.more) capture.needsPreview = true;
        }
      } on Exception {
        // Final take is independent and still reads every sample.
        capture.liveUnavailable = true;
      } finally {
        capture.readingPreview = false;
      }
    }());
  }

  // This layer owns only on-screen feedback and the native history claim.
  // The original event stream still enters the editor FIFO exactly once.
  final _waitingInk = _WaitingInk();
  _WaitingStroke? _physicalWaitingStroke;
  bool _replayingQueuedDown = false;

  void _routeDown(PointerDownEvent event) {
    _finishPageReorder();
    widget.beforeInput?.call();
    if (_pendingPencilRead == null) {
      _down(event);
      return;
    }
    final down = sample(event);
    final doc = viewport.screenToDocument(down.position);
    final index = _continuous ? _layout.pageAt(doc) : editor.pageIndex;
    final local = doc - _pageOffset;
    final hitsSelection = _selectionHandleAt(local) != null;
    if (down.device != InputDevice.stylus ||
        _physicalWaitingStroke != null ||
        coordinator.pencilTool != InputTool.pen ||
        _queuedPencilDoubleTaps != 0 ||
        coordinator.temporaryEraser.hasPendingDoubleTap ||
        hitsSelection ||
        index == null ||
        !_pageAcceptsInput(index) ||
        (!_continuous && !(Offset.zero & editor.page.size).contains(doc))) {
      _queueDown(event);
      return;
    }
    final origin = _continuous ? _layout.offsetOf(index) : Offset.zero;
    final stroke = _WaitingStroke(
      _claimPencil(event),
      origin,
      editor.notebook.pages[index].size,
      viewport.snapshot,
      widget.brush.copyWith(inkVersion: currentInkVersion),
      down,
    );
    stroke.capture.freezeFlutter = true;
    _physicalWaitingStroke = stroke;
    _waitingInk.add(stroke);
    _requestLiveInk(stroke.capture);
    _queueDown(event, stroke);
  }

  void _queueDown(PointerDownEvent event, [_WaitingStroke? preview]) {
    _pendingPointerCallbacks.add(() {
      if (preview != null) {
        if (identical(_physicalWaitingStroke, preview)) {
          _physicalWaitingStroke = null;
        }
        _waitingInk.remove(preview);
      }
      _replayingQueuedDown = true;
      try {
        _down(event, preview?.capture);
      } finally {
        _replayingQueuedDown = false;
        if (preview != null && !identical(_pencilCapture, preview.capture)) {
          _discardPencilCapture(preview.capture);
        }
      }
    });
  }

  void _trackWaiting(PointerEvent event) {
    final stroke = _physicalWaitingStroke;
    if (stroke == null ||
        stroke.capture.pointer != event.pointer ||
        event.timeStamp < stroke.downTime) {
      return;
    }
    if (event is PointerCancelEvent) {
      _physicalWaitingStroke = null;
      _waitingInk.hide(stroke);
    } else {
      stroke.append(sample(event));
      if (event is PointerMoveEvent) _requestLiveInk(stroke.capture);
      _waitingInk.repaint();
      if (event is PointerUpEvent) {
        _physicalWaitingStroke = null;
        _readHistory(stroke.capture, event.timeStamp.inMicroseconds);
      }
    }
  }

  Future<PencilStrokeHistory?> _readHistory(
    _PencilCapture capture,
    int upMicros,
  ) => capture.history ??= (() async {
    try {
      final claim = await capture.claim;
      if (claim != null && !capture.discarded) {
        return await _pencilSamples.take(claim, upMicros: upMicros);
      }
    } catch (error) {
      capture.error = error;
    }
    return null;
  })();

  void _discardPencilCapture(_PencilCapture? capture) {
    if (capture == null || capture.discarded) return;
    capture.discarded = true;
    unawaited(
      capture.claim.then((claim) async {
        if (claim != null) await _pencilSamples.discard(claim);
      }),
    );
  }

  void _invalidatePencilHistory() {
    _pencilReadGeneration++;
    _discardPencilCapture(_pencilCapture);
    _pencilCapture = null;
    _pendingPencilRead = null;
    _pendingPointerCallbacks.clear();
    _queuedPencilDoubleTaps = 0;
    _physicalWaitingStroke = null;
    for (final stroke in _waitingInk.strokes) {
      _discardPencilCapture(stroke.capture);
    }
    _waitingInk.clear();
  }

  @visibleForTesting
  int get previewSampleCount => _preview.visibleSampleCount;

  @visibleForTesting
  int get previewGeometrySampleCount => _preview.renderedSampleCount;
  final _adaptiveEraser = AdaptiveEraser();
  bool _adaptiveEraseActive = false;
  late final AnimationController _eraserAnimation;
  Timer? _eraserIdleTimer;
  double _eraserStartRadius = 9, _eraserTargetRadius = 9;
  double get _baseEraserRadius =>
      (widget.settings['eraserRadius'] as num? ?? 9).toDouble();
  double get _effectiveEraserRadius =>
      _preview.eraserRadius ?? _baseEraserRadius;

  @visibleForTesting
  double get effectiveEraserRadius => _effectiveEraserRadius;
  @visibleForTesting
  double? get displayedEraserRadius =>
      _preview.tool == InputTool.eraser && _preview.points.isNotEmpty
      ? _preview.eraserRadius
      : null;

  void _animateEraserRadius() {
    _preview.eraserRadius =
        _eraserStartRadius +
        (_eraserTargetRadius - _eraserStartRadius) *
            Curves.easeOutCubic.transform(_eraserAnimation.value);
  }

  void _targetEraserRadius(double radius) {
    if (_eraserTargetRadius == radius &&
        (_eraserAnimation.isAnimating || _effectiveEraserRadius == radius)) {
      return;
    }
    _eraserStartRadius = _effectiveEraserRadius;
    _eraserTargetRadius = radius;
    _eraserAnimation.stop();

    _eraserAnimation.duration = Duration(
      milliseconds: radius > _eraserStartRadius ? 100 : 160,
    );
    _eraserAnimation.forward(from: 0);
  }

  void _scheduleEraserIdle() {
    _eraserIdleTimer?.cancel();
    _eraserIdleTimer = Timer(const Duration(milliseconds: 300), () {
      _adaptiveEraser.reset();
      _targetEraserRadius(_baseEraserRadius);
    });
  }

  final Set<int> _pointers = {};
  final Set<int> _blockedPointers = {};
  // Keep the displayed alpha too, so undo/delete can resume an entrance
  // without flashing the paper fully opaque or replaying it from zero.
  final _appearingPages = <String, ({double from, double shown})>{};
  Size viewportSize = Size.zero;
  String? _pageId, _activePageId, _resourceSignature;
  Offset? _dragStart, _lastSignificantMove;
  Rect? _handleBounds;
  SelectionFrame? _selectionFrame, _gestureFrame;
  ({
    String pageId,
    Map<String, Set<String>> ids,
    int revision,
    SelectionFrame? frame,
  })?
  _blankSelection;
  int? _frameSignature;
  (EditorController, int, int, String)? _signatureVersion;
  int _cachedSelectionSignature = 0;
  int get _selectionSignature {
    final version = (
      editor,
      editor.revision,
      editor.selectionRevision,
      editor.page.id,
    );
    if (_signatureVersion != version) {
      _signatureVersion = version;
      // A commit notifies without changing geometry. Preserve the retained
      // rotated frame across that notification; explicit reselect still resets.
      _cachedSelectionSignature = Object.hash(
        editor.page.id,
        editor.selectionRevision,
        Object.hashAll(
          editor.selectedObjects.map(
            (o) => Object.hash(
              o.id,
              o.position,
              o.width,
              o.height,
              o.scaleX,
              o.scaleY,
              o.rotation,
              o.locked,
              o.points,
              o.strokeWidth,
              o.brush,
              o.pressureEnabled,
              o.speedEnabled,
              o.tiltEnabled,
              o.tiltShading,
              o.inkVersion,
              o.smoothing,
            ),
          ),
        ),
      );
    }
    return _cachedSelectionSignature;
  }

  SelectionFrame? get _currentFrame {
    final signature = _selectionSignature;
    if (_frameSignature == signature && _selectionFrame != null) {
      return _selectionFrame;
    }
    final bounds = editor.selectionBounds;
    if (bounds == null) {
      _selectionFrame = null;
      return null;
    }
    if (_frameSignature != signature || _selectionFrame == null) {
      _selectionFrame = _selectedText != null ? _edgeResizeFrame : null;
      _selectionFrame ??= SelectionFrame(bounds);
      _frameSignature = signature;
    }
    return _selectionFrame;
  }

  void _retainFrame(SelectionFrame? frame) {
    _selectionFrame = frame;
    _frameSignature = _selectionSignature;
  }

  bool get _canTransformSelection =>
      editor.selectedObjects.isNotEmpty &&
      editor.selectedObjects.every((o) => !o.locked);

  // A locked object still has a visible frame for unlocking, but no drag
  // surface. Explicit mixed selections can only drag from the editable part.
  SelectionFrame? get _editableSelectionFrame {
    if (!editor.hasSelection) return null;
    final objects = editor.selectedObjects;
    if (objects.every((object) => !object.locked)) return _currentFrame;
    final bounds = selectionBoundsOf(objects.where((object) => !object.locked));
    return bounds == null ? null : SelectionFrame(bounds);
  }

  String? _selectionHandleAt(Offset point) {
    final frame = _editableSelectionFrame;
    if (frame == null) return null;
    if (_canTransformSelection) {
      final resizeFrame = _edgeResizeFrame;
      // On a single line the top and bottom resize targets can overlap.
      // Keep the middle of the text draggable, even at low zoom.
      if (resizeFrame != null && _selectedText != null) {
        final rect = resizeFrame.rect;
        final local = resizeFrame.localVector(point - rect.center);
        if (local.dx.abs() < rect.width / 4 &&
            local.dy.abs() < rect.height / 4) {
          return 'body';
        }
      }
      final handle =
          resizeFrame?.edgeHit(
            point,
            viewport.scale,
            competingCorners: frame.corners,
          ) ??
          frame.hit(point, viewport.scale);
      if (handle != null) return handle;
    }
    return frame.contains(point, tolerance: 8 / viewport.scale) ? 'body' : null;
  }

  NoteObject? get _selectedText {
    final objects = editor.selectedObjects;
    if (objects.length != 1) return null;
    final object = objects.single;
    return object.type == ObjectType.text && !object.locked ? object : null;
  }

  SelectionFrame? get _edgeResizeFrame {
    final objects = editor.selectedObjects;
    if (objects.length != 1 ||
        objects.single.locked ||
        (objects.single.type != ObjectType.shape &&
            objects.single.type != ObjectType.text)) {
      return null;
    }
    final o = objects.single;
    return SelectionFrame(
      Rect.fromCenter(
        center: o.center,
        width: o.width * o.scaleX.abs(),
        height: o.height * o.scaleY.abs(),
      ),
      o.rotation,
    );
  }

  SelectionFrame? _gestureEdgeFrame;
  NoteObject? _gestureText;
  bool _lassoDragAdmitted = false;
  final _selectionMoveSnap = SelectionMoveSnap();
  bool _selectionMoveAdmitted = false;
  double _boundedScale(double requested, {String? axis}) {
    var low = 0.05, high = 20.0;
    for (final o in editor.transactionObjects.where((o) => !o.locked)) {
      for (final value in [
        if (axis != 'scaleY') o.scaleX.abs(),
        if (axis != 'scaleX') o.scaleY.abs(),
      ]) {
        if (value > 0) {
          low = math.max(low, 0.01 / value);
          high = math.min(high, 100 / value);
        }
      }
    }
    return requested.clamp(low, math.max(low, high));
  }

  void _transformHandle({
    double scale = 1,
    double scaleX = 1,
    double scaleY = 1,
    double rotation = 0,
    required Offset pivot,
    double axisRotation = 0,
  }) {
    if (_continuous) {
      editor.transformSelectionAcrossPages(
        scale: scale,
        scaleX: scaleX,
        scaleY: scaleY,
        rotation: rotation,
        pivot: pivot,
        axisRotation: axisRotation,
        gap: _layout.gap,
      );
    } else {
      editor.transformSelection(
        scale: scale,
        scaleX: scaleX,
        scaleY: scaleY,
        rotation: rotation,
        pivot: pivot,
        axisRotation: axisRotation,
        fromTransactionStart: true,
      );
    }
  }

  String? _handle;
  InputTool? _restoreTool;
  InputDevice? _handleDevice;
  int _lastMoveMicros = 0;
  Timer? _shapeHoldTimer;
  int? _releaseMicros;
  bool _fitScheduled = false;
  bool _animateFit = false;
  bool _selectingPage = false, _fitting = false, _mediaScheduled = false;
  bool _navigationPending = false;
  bool _resizeScheduled = false;
  Offset _resizeDelta = Offset.zero;
  late ContinuousPageLayout _layout;
  late List<NotePage> _layoutSourcePages;
  late Set<String> _layoutPageIds;
  late bool _scratchpadMode;
  final _scratchpadViews = <String, ({ViewportSnapshot view, Size size})>{};
  late final AnimationController _viewAnimation;
  late final AnimationController _pageReorderAnimation;
  Map<int, Offset> _pageReorderFrom = const {};
  Map<String, ({NotePage page, Offset position, double opacity})>
  _departingPages = const {};
  late final AnimationController _rotationAnimation;
  late final Ticker _navigationRotationTicker;
  NavigationTransform? _navigationTransform, _pendingNavigation;
  Duration _navigationRotationStartTime = Duration.zero;
  static const _navigationRotationDuration = Duration(milliseconds: 160);
  double _navigationRotationStart = 0, _navigationRotationTarget = 0;
  bool _rotationIntent = false;
  late ViewportSnapshot _lastViewport;
  Set<String>? _rotationPages, _gestureStartPages;
  bool _rotationIsolating = false;
  ViewportSnapshot? _viewStart, _viewEnd;
  bool _translatingPage = false;
  ViewportSnapshot? _trackpadStart;
  Offset? _trackpadAnchor;
  int? _trackpadPointer;
  BrushPreset? _strokeBrush;
  Timer? _mediaResolutionTimer;
  bool _mediaNeedsImmediate = false;
  int _mediaPlanCount = 0;
  @visibleForTesting
  int get mediaPlanCount => _mediaPlanCount;
  String? _failedMediaSignature;
  DateTime? _mediaRetryAfter;
  EditorController get editor => widget.editor;
  ViewportController get viewport => widget.viewport;
  InteractionCoordinator get coordinator => widget.coordinator;
  bool get _continuous =>
      widget.focusDocument == null && !editor.notebook.scratchpadMode;
  bool get _scratchpad =>
      widget.focusDocument == null && editor.notebook.scratchpadMode;
  Offset get _pageOffset =>
      _continuous ? _layout.offsetOf(editor.pageIndex) : Offset.zero;
  Offset screenToPage(Offset point) =>
      viewport.screenToDocument(point) - _pageOffset;

  /// Initial inserted-image geometry uses the actual canvas, not raw pixels.
  NoteObject placeInsertedImage(
    NoteObject object, {
    Offset? anchor,
    String? pageId,
  }) {
    final index = _imagePageIndex(pageId);
    final target = editor.notebook.pages[index];
    final size = _insertedImageSize(object, target.size);
    var center = screenToPage(viewportSize.center(Offset.zero));
    if (index != editor.pageIndex) {
      center += _layout.offsetOf(editor.pageIndex) - _layout.offsetOf(index);
    }
    final desired = anchor ?? center - Offset(size.width / 2, size.height / 2);
    final position = initialImagePosition(desired, size, target.size);
    return object.copyWith(
      position: position,
      width: size.width,
      height: size.height,
    );
  }

  List<NoteObject> placeInsertedImages(
    List<NoteObject> images, {
    String? pageId,
    Rect? replacement,
  }) {
    if (images.isEmpty) return const [];
    if (images.length == 1 && replacement == null) {
      return [placeInsertedImage(images.single, pageId: pageId)];
    }
    final index = _imagePageIndex(pageId);
    final size = editor.notebook.pages[index].size;
    final paper = Offset.zero & size;
    final offset = _continuous ? _layout.offsetOf(index) : Offset.zero;
    final visiblePaper = replacement == null
        ? visibleImageBatchArea(paper, [
            for (final p in _viewportCorners(viewport.snapshot)) p - offset,
          ])
        : Rect.zero;
    final rects = initialImageBatchRects(
      [for (final image in images) _insertedImageSize(image, size)],
      visiblePaper.isEmpty ? paper : visiblePaper,
      replacement: replacement,
    );
    return [
      for (var i = 0; i < images.length; i++)
        images[i].copyWith(
          position: rects[i].topLeft,
          width: rects[i].width,
          height: rects[i].height,
        ),
    ];
  }

  int _imagePageIndex(String? pageId) {
    final index = pageId == null
        ? editor.pageIndex
        : editor.notebook.pages.indexWhere((p) => p.id == pageId);
    if (index < 0) throw ArgumentError.value(pageId, 'pageId', '页面不存在');
    return index;
  }

  Size _insertedImageSize(NoteObject object, Size paperSize) =>
      initialImageSize(
        aspectSize: Size(object.width, object.height),
        viewportSize: viewportSize,
        pageSize: paperSize,
        scale: viewport.scale,
        rotation: viewport.rotation,
      );

  /// Returns visible, input-enabled paper under a drop, excluding page gaps.
  ({int pageIndex, Offset point})? dropTarget(Offset local) {
    final document = viewport.screenToDocument(local);
    final index = _continuous ? _layout.pageAt(document) : editor.pageIndex;
    if (index == null || !_pageAcceptsInput(index)) return null;
    final point = _continuous ? _layout.toPage(index, document) : document;
    if (!(Offset.zero & editor.notebook.pages[index].size).contains(point)) {
      return null;
    }
    return (pageIndex: index, point: point);
  }

  Rect? externalSelectionBounds(Offset global) {
    final object = editor.selectedObjects.singleOrNull;
    if (object == null || object.locked) return null;
    final frame = _currentFrame;
    final box = context.findRenderObject();
    if (frame == null ||
        box is! RenderBox ||
        (object.type != ObjectType.image && object.type != ObjectType.text)) {
      return null;
    }
    final local = box.globalToLocal(global);
    final point = viewport.screenToDocument(local) - _pageOffset;
    if (!frame.contains(point) || _selectionHandleAt(point) != 'body') {
      return null;
    }
    final corners = frame.corners.map(
      (p) => box.localToGlobal(pageToScreen(p)),
    );
    return Rect.fromLTRB(
      corners.map((p) => p.dx).reduce(math.min),
      corners.map((p) => p.dy).reduce(math.min),
      corners.map((p) => p.dx).reduce(math.max),
      corners.map((p) => p.dy).reduce(math.max),
    );
  }

  bool placeExternalSelection(Offset origin, Offset destination) {
    final box = context.findRenderObject();
    if (box is! RenderBox || !_canTransformSelection) return false;
    final delta =
        viewport.screenToDocument(box.globalToLocal(destination)) -
        viewport.screenToDocument(box.globalToLocal(origin));
    if (delta.distanceSquared == 0) return false;
    editor.beginTransaction('移动对象');
    _moveSelectionOffset(delta);
    editor.commitTransaction();
    return true;
  }

  Offset pageToScreen(Offset point) =>
      viewport.documentToScreen(point + _pageOffset);
  bool _canPresentInkSeparately() {
    // Platform views are composed after Skia samples a glass backdrop.
    // Route marks inside that sampling footprint through Flutter instead.
    final allow = widget.canSeparateInk, bounds = _preview.bounds;
    if (allow == null ||
        bounds == null ||
        _preview.tool != InputTool.pen ||
        _preview.shape != null ||
        _waitingInk.strokes.any((s) => s.visible) ||
        _currentFrame != null) {
      return false;
    }
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return false;
    final local = MatrixUtils.transformRect(
      viewport.matrix,
      bounds
          .inflate(inkRadiusFactor(_preview.brush) * _preview.brush.width + 1)
          .shift(_pageOffset),
    );
    return allow(MatrixUtils.transformRect(box.getTransformTo(null), local));
  }

  Rect get _documentViewport {
    return boundsOfPoints(_viewportCorners(viewport.snapshot));
  }

  List<Offset> _viewportCorners(ViewportSnapshot snapshot) => [
    Offset.zero,
    Offset(viewportSize.width, 0),
    viewportSize.bottomRight(Offset.zero),
    Offset(0, viewportSize.height),
  ].map(snapshot.screenToDocument).toList();

  Set<String> _pagesInViewport(ViewportSnapshot snapshot) => {
    for (final index in _layout.pagesIntersectingPolygon(
      _viewportCorners(snapshot),
    ))
      _layout.pages[index].id,
  };

  bool _pageAcceptsInput(int index) => !_continuous
      ? index == editor.pageIndex
      : _rotationPages == null ||
            _rotationPages!.contains(_layout.pages[index].id);

  double _pageOpacity(int index) => _pageAcceptsInput(index)
      ? 1
      : 1 - Curves.easeInOut.transform(_rotationAnimation.value);

  void _updateRotationVisibility(ViewportSnapshot previous) {
    final aligned = math.sin(viewport.rotation).abs() <= math.sin(math.pi / 90);
    final rotationChanged =
        (viewport.rotation - previous.rotation).abs() > 1e-8;
    if (!aligned && rotationChanged && !_rotationIsolating) {
      // Keep the page identities and document geometry from rotation start.
      // A pinch or pan alone never starts isolation. Fast direction reversals
      // reuse the in-flight group so pages do not flash during either fade.
      _rotationPages ??= _gestureStartPages ?? _pagesInViewport(previous);
      if (_rotationPages!.isEmpty) _rotationPages!.add(editor.page.id);
      _rotationIsolating = true;
      _rotationAnimation.forward();
    } else if (aligned && _rotationIsolating) {
      _rotationIsolating = false;
      _rotationAnimation.reverse();
    }
  }

  void _attachNavigation(InteractionCoordinator owner) {
    owner.onNavigationStart = _beginNavigation;
    owner.onNavigationUpdate = _updateNavigation;
    owner.onNavigationEnd = _endNavigation;
  }

  void _detachNavigation(InteractionCoordinator owner) {
    if (owner.onNavigationStart == _beginNavigation) {
      owner.onNavigationStart = null;
    }
    if (owner.onNavigationUpdate == _updateNavigation) {
      owner.onNavigationUpdate = null;
    }
    if (owner.onNavigationEnd == _endNavigation) {
      owner.onNavigationEnd = null;
    }
  }

  void _stopNavigationRotation() {
    _audit.end(_auditCanvas, cancelled: true);
    _trackpadStart = null;
    _trackpadAnchor = null;
    _trackpadPointer = null;
    _navigationRotationTicker.stop();
    _navigationTransform = _pendingNavigation = null;
    _rotationIntent = false;
    _gestureStartPages = null;
  }

  void _startAuditNavigation({bool singleTouch = false}) {
    if (_audit.enabled) {
      _audit.start(
        _auditCanvas,
        trackpad: _auditTrackpad,
        singleTouch: singleTouch,
        size: viewportSize,
        pixelRatio: MediaQuery.devicePixelRatioOf(context),
        viewport: viewport.snapshot,
        contacts: _auditTouches,
        objectCount: editor.notebook.pages.fold(
          0,
          (n, page) => n + page.objects.length,
        ),
        pageCount: editor.notebook.pages.length,
      );
    }
  }

  void _beginNavigation() {
    _stopViewAnimation();
    _stopNavigationRotation();
    _startAuditNavigation();
    // Capture actual, accepted navigation contacts, not palms or blocked IDs.
    // Preserve this group even if a quick gesture lifts before its first frame.
    if (_continuous && _rotationPages == null) {
      _gestureStartPages = _pagesInViewport(viewport.snapshot);
    }
  }

  void _startTrackpad(PointerPanZoomStartEvent event) {
    _finishPageReorder();
    widget.beforeInput?.call();
    // Do not move the coordinate frame beneath an in-progress pen/touch stroke,
    // including one owned by the fine-writing window of this document.
    final canvases = _canvases[editor] ?? {this};
    if (_hasDirectInput) {
      return;
    }
    _stopViewAnimation();
    for (final canvas in canvases) {
      if (canvas != this) canvas._stopNavigationRotation();
    }
    _auditTrackpad = true;
    _beginNavigation();
    _auditTrackpad = false;
    viewport.beginGesture();
    _trackpadStart = viewport.snapshot;
    _trackpadAnchor = event.localPosition;
    _trackpadPointer = event.pointer;
  }

  bool get _hasDirectInput => (_canvases[editor] ?? {this}).any(
    (canvas) =>
        canvas._pointers.isNotEmpty ||
        canvas.coordinator.hasActiveTransaction ||
        canvas.coordinator.fingerState != FingerState.idle,
  );

  void _updateTrackpad(PointerPanZoomUpdateEvent event) {
    final start = _trackpadStart;
    final anchor = _trackpadAnchor;
    if (start == null || anchor == null || event.pointer != _trackpadPointer) {
      return;
    }
    // localPan in Flutter's transformed event includes the ancestor's
    // translation; convert a displacement, not a position (offset canvases).
    final pan = PointerEvent.transformDeltaViaPositions(
      transform: event.transform,
      untransformedDelta: event.pan,
      untransformedEndPosition: event.position + event.pan,
    );
    if (!event.scale.isFinite ||
        event.scale <= 0 ||
        !event.rotation.isFinite ||
        !pan.dx.isFinite ||
        !pan.dy.isFinite) {
      return;
    }
    // Pan, scale and rotation are cumulative from gesture start, not deltas.
    // Reuse touch navigation's angle intent, animation and page isolation.
    _updateNavigation(
      NavigationTransform(
        start: start,
        startFocalPoint: anchor,
        focalPoint: anchor + pan,
        scaleFactor: event.scale,
        rotationDelta: event.rotation,
      ),
    );
  }

  void _endTrackpad(PointerPanZoomEndEvent event) {
    if (event.pointer != _trackpadPointer) return;
    _trackpadStart = null;
    _trackpadAnchor = null;
    _trackpadPointer = null;
    _endNavigation(false);
  }

  void _endNavigation(bool cancelled) {
    _audit.end(_auditCanvas, cancelled: cancelled);
    if (cancelled) _stopNavigationRotation();
    // A normal release lets the last intended angle settle. A new down, cancel,
    // fit or resize stops that tail at the visible transform before input starts.
  }

  void _applyNavigationAngle(double angle) {
    final transform = _navigationTransform;
    if (transform == null) return;
    final anchor = transform.start.screenToDocument(transform.startFocalPoint);
    final scale = (transform.start.scale * transform.scaleFactor).clamp(
      viewport.minScale,
      viewport.maxScale,
    );
    viewport.setTransform(
      scale: scale,
      rotation: angle,
      translation: transform.focalPoint - rotateOffset(anchor * scale, angle),
    );
  }

  void _updateNavigation(NavigationTransform transform) {
    _audit.target(
      _auditCanvas,
      focalPoint: transform.focalPoint,
      startFocalPoint: transform.startFocalPoint,
      scaleFactor: transform.scaleFactor,
      rotationDelta: transform.rotationDelta,
      start: transform.start,
    );
    _navigationTransform = _pendingNavigation = transform;
    // Do not delay pan or pinch while deciding whether rotation is intentional.
    // Reuse the displayed angle so the content under the focal point stays put.
    _applyNavigationAngle(viewport.rotation);
    if (!_navigationRotationTicker.isActive) {
      _navigationRotationStart = _navigationRotationTarget = viewport.rotation;
      _navigationRotationStartTime = Duration.zero;
      _navigationRotationTicker.start();
    }
  }

  void _animateNavigationRotation(Duration elapsed) {
    // Advance the existing motion before retargeting. Otherwise a new finger
    // sample every frame would reset progress to zero indefinitely and all
    // rotation would be postponed until the fingers stopped moving.
    final distance = _navigationRotationTarget - _navigationRotationStart;
    var progress = distance.abs() < 1e-10
        ? 1.0
        : ((elapsed - _navigationRotationStartTime).inMicroseconds /
                  _navigationRotationDuration.inMicroseconds)
              .clamp(0.0, 1.0);
    if (distance.abs() >= 1e-10) {
      final t = Curves.easeOutCubic.transform(progress);
      _applyNavigationAngle(_navigationRotationStart + distance * t);
    }
    final pending = _pendingNavigation;
    _pendingNavigation = null;
    if (pending != null) {
      // Both fingers often report sequentially in one frame. Judge only their
      // latest pair, so an intermediate diagonal during a pan cannot rotate.
      final startAngle = math.atan2(
        math.sin(pending.start.rotation),
        math.cos(pending.start.rotation),
      );
      final intentThreshold = startAngle.abs() < 1e-6
          ? math.pi / 12
          : math.pi / 60;
      if (!_rotationIntent && pending.rotationDelta.abs() > intentThreshold) {
        _rotationIntent = true;
      }
      final target = _rotationIntent
          ? viewport.snap.update(pending.start.rotation + pending.rotationDelta)
          : pending.start.rotation;
      if ((target - _navigationRotationTarget).abs() > 1e-10) {
        _navigationRotationStart = viewport.rotation;
        _navigationRotationTarget = target;
        _navigationRotationStartTime = elapsed;
        progress = (target - viewport.rotation).abs() < 1e-10 ? 1 : 0;
      }
    }
    if (progress == 1) {
      _navigationRotationTicker.stop();
      _navigationTransform = null;
      if (_pointers.isEmpty) _gestureStartPages = null;
    }
  }

  @override
  void initState() {
    super.initState();
    _browserPenInput.start();
    _eraserAnimation = AnimationController(
      animationBehavior: AnimationBehavior.preserve,
      vsync: this,
    )..addListener(_animateEraserRadius);
    _scribbleFade =
        AnimationController(
          animationBehavior: AnimationBehavior.preserve,
          vsync: this,
          duration: ScribbleFadePatch.duration,
        )..addStatusListener((status) {
          if (status == AnimationStatus.completed) {
            setState(_clearScribbleFade);
          }
        });
    _scribbleOpacity = ReverseAnimation(_scribbleFade);
    _removeBrowserWheelZoom = installBrowserWheelZoom(_consumeBrowserWheelZoom);
    (_canvases[editor] ??= {}).add(this);
    _audit.setEnabled(featureEnabled(widget.settings, 'gestureAuditEnabled'));
    SchedulerBinding.instance.addTimingsCallback(_auditFrame);
    _scratchpadMode = editor.notebook.scratchpadMode;
    _layoutSourcePages = editor.notebook.pages;
    _layout = ContinuousPageLayout(_layoutSourcePages);
    _layoutPageIds = _layoutSourcePages.map((page) => page.id).toSet();
    _lastViewport = viewport.snapshot;
    _navigationRotationTicker = createTicker(_animateNavigationRotation);
    _attachNavigation(coordinator);
    _viewAnimation = AnimationController(
      animationBehavior: AnimationBehavior.preserve,
      vsync: this,
      duration: const Duration(milliseconds: 220),
    )..addListener(_animateViewport);
    _pageReorderAnimation =
        AnimationController(
          animationBehavior: AnimationBehavior.preserve,
          vsync: this,
          duration: const Duration(milliseconds: 220),
        )..addStatusListener((status) {
          if (status == AnimationStatus.completed) {
            _pageReorderFrom = const {};
            _departingPages = const {};
            _scheduleMedia();
          }
        });
    _rotationAnimation =
        AnimationController(
          animationBehavior: AnimationBehavior.preserve,
          vsync: this,
          duration: const Duration(milliseconds: 220),
        )..addStatusListener((status) {
          if (status == AnimationStatus.dismissed && !_rotationIsolating) {
            _rotationPages = null;
          }
          if (status == AnimationStatus.dismissed ||
              status == AnimationStatus.completed) {
            _scheduleMedia();
          }
        });
    editor.addListener(_editorChanged);
    viewport.addListener(_viewportChanged);
    _editorChanged();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _scheduleMedia(settle: true);
  }

  @override
  void didUpdateWidget(NoteCanvas oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.settings['shapeAssist'] == false) {
      _shapeHoldTimer?.cancel();
      _preview.setShape(null);
    }
    _audit.setEnabled(featureEnabled(widget.settings, 'gestureAuditEnabled'));
    if (oldWidget.viewport != viewport) {
      _stopNavigationRotation();
      oldWidget.viewport.removeListener(_viewportChanged);
      viewport.addListener(_viewportChanged);
      _lastViewport = viewport.snapshot;
    }
    if (oldWidget.editor != editor) {
      _clearScribbleFade();
      _canvases[oldWidget.editor]?.remove(this);
      if (_canvases[oldWidget.editor]?.isEmpty ?? false) {
        _canvases.remove(oldWidget.editor);
      }
      (_canvases[editor] ??= {}).add(this);
    }
    if (oldWidget.editor != editor || oldWidget.coordinator != coordinator) {
      _invalidatePencilHistory();
      _stopNavigationRotation();
      _detachNavigation(oldWidget.coordinator);
      oldWidget.editor.removeListener(_editorChanged);
      if (oldWidget.coordinator.hasActiveTransaction ||
          oldWidget.coordinator.fingerState != FingerState.idle) {
        oldWidget.coordinator.cancelAll();
      }
      oldWidget.editor.cancelTransaction();
      _finishHandle(coordinatorOverride: oldWidget.coordinator);
      _clearGesture();
      _pointers.clear();
      _blockedPointers.clear();
      _auditTouches.clear();
      _pageId = null;
      editor.addListener(_editorChanged);
      _attachNavigation(coordinator);
    }
    if (oldWidget.media != widget.media) {
      if (oldWidget.focusDocument == null) oldWidget.media.unpinPage();
      _resourceSignature = null;
      _mediaResolutionTimer?.cancel();
    }
    if (oldWidget.focusDocument != widget.focusDocument) {
      cancel();
      _rotationIsolating = false;
      _rotationAnimation.value = 0;
      _rotationPages = null;
      _scheduleFit();
    }
    // The editor listener owns document/layout invalidation. Parent rebuilds
    // also follow every viewport update; treating them as document edits would
    // bypass the media debounce and rescan all pages/visible objects per frame.
    if (oldWidget.editor != editor ||
        oldWidget.coordinator != coordinator ||
        oldWidget.focusDocument != widget.focusDocument) {
      _editorChanged();
    } else if (oldWidget.media != widget.media) {
      _scheduleMedia();
    } else if (oldWidget.viewport != viewport) {
      _scheduleMedia(settle: true);
    }
  }

  void _editorChanged() {
    final pages = editor.notebook.pages;
    // Notebook owns an unmodifiable list and NotePage's geometry is final.
    // Equal members therefore preserve both the page models and their layout.
    final samePages =
        identical(pages, _layoutSourcePages) ||
        listEquals(pages, _layoutSourcePages);
    final modeChanged = _scratchpadMode != editor.notebook.scratchpadMode;
    final wasScratchpad = _scratchpadMode && widget.focusDocument == null;
    _scratchpadMode = editor.notebook.scratchpadMode;
    final previousLayout = _layout;
    final previousIndex = _pageId == null
        ? -1
        : samePages && _pageId == editor.page.id
        ? editor.pageIndex
        : _layout.pages.indexWhere((p) => p.id == _pageId);
    final previousOffset = previousIndex >= 0
        ? _layout.offsetOf(previousIndex)
        : null;
    final oldPageIds = _layoutPageIds;
    final previousView = _documentViewport;
    final oldIndex = samePages
        ? editor.pageIndex
        : _layout.pages.indexWhere((p) => p.id == editor.page.id);
    final oldOffset = oldIndex >= 0 ? _layout.offsetOf(oldIndex) : null;
    if (wasScratchpad &&
        !_fitScheduled &&
        _pageId != null &&
        _pageId != editor.page.id) {
      _scratchpadViews[_pageId!] = (
        view: _viewAnimation.isAnimating ? _viewEnd! : viewport.snapshot,
        size: viewportSize,
      );
    }
    if (!samePages) {
      _layout = ContinuousPageLayout(pages);
      _layoutPageIds = pages.map((page) => page.id).toSet();
    }
    _layoutSourcePages = pages;
    if (modeChanged && widget.focusDocument == null) {
      _stopViewAnimation();
      _stopNavigationRotation();
      _finishPageReorder();
      _rotationIsolating = false;
      _rotationAnimation.value = 0;
      _rotationPages = null;
      final offset = _scratchpad
          ? (previousOffset ?? Offset.zero)
          : -_layout.offsetOf(editor.pageIndex);
      _fitting = true;
      viewport.pan(rotateOffset(offset * viewport.scale, viewport.rotation));
      _fitting = false;
      _resourceSignature = null;
    }
    if (_scribblePatches.isNotEmpty) {
      // Undo, redo or another edit on this paper must never blend in a stale
      // document revision. Navigation and edits on other pages keep the fade.
      _scribblePatches = {
        for (final page in _layout.pages)
          if (_scribblePatches[page.id] case final patch?
              when identical(patch.after, page))
            page.id: patch,
      };
      for (final id in _scribblePictures.keys.toList()) {
        if (!_scribblePatches.containsKey(id)) {
          _scribblePictures.remove(id)!.dispose();
        }
      }
      if (_scribblePatches.isEmpty) _clearScribbleFade();
    }
    final currentPageIds = _layoutPageIds;
    if (!samePages) {
      _scratchpadViews.removeWhere((id, _) => !currentPageIds.contains(id));
    }
    final reordered =
        !samePages &&
        _continuous &&
        _pageId == editor.page.id &&
        oldOffset != null &&
        !_sameRetainedPageOrder(previousLayout, oldPageIds, currentPageIds);
    final removed =
        !samePages &&
        _continuous &&
        oldPageIds.difference(currentPageIds).isNotEmpty;
    final retargetDeletion =
        !samePages &&
        _continuous &&
        _departingPages.isNotEmpty &&
        !setEquals(oldPageIds, currentPageIds);
    final animateStructure = reordered || removed || retargetDeletion;
    final documentShift = _pageId == editor.page.id && oldOffset != null
        ? _pageOffset - oldOffset
        : Offset.zero;
    if (!samePages) {
      _appearingPages.addEntries(
        currentPageIds
            .difference(oldPageIds)
            .map((id) => MapEntry(id, (from: 0.0, shown: 0.0))),
      );
    }
    final sameSheet = !modeChanged && _continuous && _pageId == editor.page.id;
    if (sameSheet &&
        oldOffset != null &&
        editor.page.background.kind == BackgroundKind.markdown &&
        previousLayout.pages[oldIndex].size != editor.page.size &&
        _matchesWidthFit(
          viewportSize,
          previousLayout.pages[oldIndex].width,
          oldOffset,
        )) {
      // The type size stays constant in paper units. Keep a width-fit reader
      // at the same relative height on this sheet as its aspect ratio changes.
      _stopViewAnimation();
      final oldTop = viewport.documentToScreen(oldOffset).dy;
      final scale = (viewportSize.width / editor.page.width).clamp(
        viewport.minScale,
        viewport.maxScale,
      );
      final heightRatio =
          editor.page.height *
          scale /
          (previousLayout.pages[oldIndex].height * viewport.scale);
      final top = oldTop < 0 ? oldTop * heightRatio : oldTop;
      _fitting = true;
      viewport.setTransform(
        translation: Offset(0, top) - _pageOffset * scale,
        scale: scale,
        rotation: 0,
      );
      _fitting = false;
    } else if (sameSheet && oldOffset != null && oldOffset != _pageOffset) {
      if (animateStructure) _stopViewAnimation();
      _fitting = true;
      viewport.pan(
        rotateOffset(
          (oldOffset - _pageOffset) * viewport.scale,
          viewport.rotation,
        ),
      );
      _fitting = false;
    }
    if (animateStructure) {
      _captureDepartingPages(
        previousLayout,
        previousView,
        currentPageIds,
        documentShift,
      );
      _startPageReorder(previousLayout, previousView, documentShift);
    } else if ((_pageReorderFrom.isNotEmpty || _departingPages.isNotEmpty) &&
        (_pageId != editor.page.id ||
            (!samePages &&
                !listEquals(previousLayout.bounds, _layout.bounds)))) {
      _finishPageReorder();
    }
    if (!samePages) {
      _appearingPages.removeWhere((id, _) => !currentPageIds.contains(id));
    }
    if (_pageId != editor.page.id) {
      // Focusing the paper under this queued down is part of input replay;
      // it must not cancel the remaining physical strokes. Explicit navigation
      // and lifecycle changes still invalidate pending input.
      if (!(_selectingPage && _replayingQueuedDown)) _invalidatePencilHistory();
      final hadPage = _pageId != null;
      // Set identity before cancellation, which may synchronously notify again.
      _pageId = editor.page.id;
      if (!_selectingPage &&
          (coordinator.hasActiveTransaction ||
              coordinator.fingerState != FingerState.idle)) {
        _retainFrame(null);
        coordinator.cancelAll();
      }
      _clearGesture();
      _finishHandle();
      _resourceSignature = null;
      if (!_selectingPage) {
        if (hadPage &&
            _continuous &&
            oldIndex >= 0 &&
            previousOffset != null &&
            !_fitScheduled) {
          _translateToPage(previousOffset);
        } else if (!retargetDeletion) {
          _scheduleFit(animate: hadPage);
        }
      }
    }
    _scheduleMedia();
  }

  bool _sameRetainedPageOrder(
    ContinuousPageLayout previous,
    Set<String> before,
    Set<String> after,
  ) {
    // Reordering may replenish automatic blank pages. Their appearance must
    // not suppress the movement of the existing pages.
    var oldIndex = 0;
    for (final page in _layout.pages) {
      if (!before.contains(page.id)) continue;
      while (!after.contains(previous.pages[oldIndex].id)) {
        oldIndex++;
      }
      if (previous.pages[oldIndex++].id != page.id) return false;
    }
    return true;
  }

  void _captureDepartingPages(
    ContinuousPageLayout previous,
    Rect view,
    Set<String> currentIds,
    Offset shift,
  ) {
    final progress = Curves.easeInOutCubic.transform(
      _pageReorderAnimation.value,
    );
    final departing =
        <String, ({NotePage page, Offset position, double opacity})>{
          for (final entry in _departingPages.entries)
            if (entry.value.opacity * (1 - progress) > .001)
              entry.key: (
                page: entry.value.page,
                position: entry.value.position + shift,
                opacity: entry.value.opacity * (1 - progress),
              ),
        };
    // A page travelling out of its old slot can still be on screen even
    // when its new document slot is outside the viewport.
    for (final index in {
      ...previous.visiblePages(view),
      ..._pageReorderFrom.keys,
    }) {
      final page = previous.pages[index];
      if (currentIds.contains(page.id)) continue;
      final target = previous.offsetOf(index);
      final from = _pageReorderFrom[index];
      departing[page.id] = (
        page: page,
        position:
            (from == null ? target : Offset.lerp(from, target, progress)!) +
            shift,
        opacity: _appearingPages[page.id]?.shown ?? 1,
      );
    }
    _departingPages = departing;
  }

  void _startPageReorder(
    ContinuousPageLayout previous,
    Rect previousView,
    Offset documentShift,
  ) {
    _stopViewAnimation();
    if (viewportSize.isEmpty) {
      _finishPageReorder();
      return;
    }
    final oldIndices = {
      for (var i = 0; i < previous.pages.length; i++) previous.pages[i].id: i,
    };
    final oldVisible = {
      for (final index in previous.visiblePages(previousView))
        previous.pages[index].id,
      for (final index in _pageReorderFrom.keys) previous.pages[index].id,
    };
    final nextVisible = _layout.visiblePages(_documentViewport).toSet();
    final progress = Curves.easeInOutCubic.transform(
      _pageReorderAnimation.value,
    );
    final from = <int, Offset>{};
    for (var index = 0; index < _layout.pages.length; index++) {
      final id = _layout.pages[index].id;
      if (!oldVisible.contains(id) &&
          !nextVisible.contains(index) &&
          !_departingPages.containsKey(id)) {
        continue;
      }
      final oldIndex = oldIndices[id];
      if (oldIndex == null) {
        // Undo resurrects a paper that is still fading. Transfer the displayed
        // frame to the live paper; do not draw a stationary duplicate beneath it.
        final returning = _departingPages[id];
        if (returning != null) {
          from[index] = returning.position;
          _appearingPages[id] = (
            from: returning.opacity,
            shown: returning.opacity,
          );
        }
        continue;
      }
      final oldPosition = previous.offsetOf(oldIndex);
      final earlier = _pageReorderFrom[oldIndex];
      final position =
          (earlier == null
              ? oldPosition
              : Offset.lerp(earlier, oldPosition, progress)!) +
          documentShift;
      if (position != _layout.offsetOf(index)) from[index] = position;
    }
    final liveIds = _layout.pages.map((page) => page.id).toSet();
    _departingPages = {
      for (final entry in _departingPages.entries)
        if (!liveIds.contains(entry.key)) entry.key: entry.value,
    };
    if (from.isEmpty && _departingPages.isEmpty) {
      _finishPageReorder();
      return;
    }
    _pageReorderFrom = from;
    _pageReorderAnimation.forward(from: 0);
  }

  void _finishPageReorder() {
    if (_pageReorderFrom.isEmpty && _departingPages.isEmpty) return;
    _pageReorderFrom = const {};
    _departingPages = const {};
    _pageReorderAnimation.value = 1;
  }

  int _pdfPixelsFor(NotePage page) => pdfDisplayPixels(
    pageSize: page.size,
    crop: page.background.crop,
    scale: viewport.scale,
    devicePixelRatio: MediaQuery.maybeOf(context)?.devicePixelRatio ?? 1,
  );

  Map<String, ImagePixelDemand> _visibleImageDemands(List<NotePage> pages) {
    final result = <String, ImagePixelDemand>{};
    final dpr = MediaQuery.maybeOf(context)?.devicePixelRatio ?? 1;
    final view = _documentViewport;
    for (final page in pages) {
      final index = _layout.pages.indexWhere((p) => p.id == page.id);
      final offset = !_continuous
          ? Offset.zero
          : index >= 0
          ? _layout.offsetOf(index)
          : _departingPages[page.id]!.position;
      final demands = pageImagePixelDemands(
        page,
        view.shift(-offset),
        viewport.scale,
        dpr,
      );
      for (final entry in demands.entries) {
        final previous = result[entry.key];
        result[entry.key] = previous == null
            ? entry.value
            : mergeImagePixelDemand(previous, entry.value);
      }
    }
    return result;
  }

  void _selectPageWithoutMoving(int index) {
    if (index == editor.pageIndex) return;
    _selectingPage = true;
    try {
      editor.setPage(index, preserveSelection: true);
    } finally {
      _selectingPage = false;
    }
  }

  void _viewportChanged() {
    if (!kIsWeb) {
      _rasterViewSettled = false;
      _rasterSettleTimer?.cancel();
      _rasterSettleTimer = Timer(const Duration(milliseconds: 160), () {
        if (mounted) setState(() => _rasterViewSettled = true);
      });
    }
    _audit.applied(_auditCanvas, viewport.snapshot);
    _scheduleMedia(settle: true);
    if (!_continuous) return;
    final previous = _lastViewport;
    _lastViewport = viewport.snapshot;
    if (!viewportSize.isEmpty) _updateRotationVisibility(previous);
    if (_pointers.isNotEmpty &&
        coordinator.fingerState == FingerState.navigating) {
      _navigationPending = true;
    }
    if (_fitting ||
        _pointers.isNotEmpty ||
        editor.hasTransaction ||
        editor.hasSelection ||
        viewportSize.isEmpty) {
      return;
    }
    final index = _layout.pageAt(
      viewport.screenToDocument(viewportSize.center(Offset.zero)),
    );
    if (index != null && _pageAcceptsInput(index)) {
      _selectPageWithoutMoving(index);
    }
  }

  void _scheduleMedia({bool settle = false}) {
    // A document/asset edit wins over viewport-only requests in the same frame.
    _mediaNeedsImmediate = _mediaNeedsImmediate || !settle;
    if (_mediaScheduled) return;
    _mediaScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _mediaScheduled = false;
      final immediate = _mediaNeedsImmediate;
      _mediaNeedsImmediate = false;
      if (!mounted || viewportSize.isEmpty) return;
      _mediaResolutionTimer?.cancel();
      if (immediate) {
        _prepareVisibleMedia();
      } else {
        // Defer the O(objects) demand scan as well as decoding. During a pinch,
        // the already cached preview remains on screen and only this timer moves.
        _mediaResolutionTimer = Timer(
          const Duration(milliseconds: 140),
          _prepareVisibleMedia,
        );
      }
    });
  }

  void _prepareVisibleMedia() {
    if (!mounted || viewportSize.isEmpty) return;
    _mediaPlanCount++;
    // Read current state here, not snapshots captured before the debounce.
    final indices = _continuous
        ? {..._layout.visiblePages(_documentViewport), ..._pageReorderFrom.keys}
        : {editor.pageIndex};
    final nearby = <int>{};
    if (_continuous && indices.isNotEmpty) {
      final first = indices.reduce(math.min), last = indices.reduce(math.max);
      for (final index in [first - 1, last + 1]) {
        if (index >= 0 &&
            index < editor.notebook.pages.length &&
            editor.notebook.pages[index].background.kind.isDocument) {
          nearby.add(index);
        }
      }
    }
    final pages = [
      for (final index in indices)
        if (_pageOpacity(index) > 0) editor.notebook.pages[index],
      for (final entry in _departingPages.values)
        if (!_layout.pages.any((page) => page.id == entry.page.id)) entry.page,
      for (final index in nearby) editor.notebook.pages[index],
    ];
    final resolutions = {
      for (final page in pages)
        page.id: nearby.any((i) => editor.notebook.pages[i].id == page.id)
            ? math.min(1024, _pdfPixelsFor(page))
            : _pdfPixelsFor(page),
    };
    final imageDemands = _visibleImageDemands(pages);
    final imageIds = imageDemands.keys.toList()..sort();
    final imageSignature = imageIds
        .map(
          (id) => '$id:${imageDemands[id]!.width}:${imageDemands[id]!.height}',
        )
        .join(',');
    final pageSignature = pages
        .map(
          (page) =>
              '${page.id}:${page.background.kind.name}:'
              '${widget.media.backgroundKey(page, pixels: resolutions[page.id]!)}',
        )
        .join('|');
    final signature = '$pageSignature|images:$imageSignature';
    if (signature == _failedMediaSignature &&
        _mediaRetryAfter != null &&
        DateTime.now().isBefore(_mediaRetryAfter!)) {
      return;
    }
    if (signature == _resourceSignature) return;
    _resourceSignature = signature;
    widget.media
        .preparePages(
          pages,
          pdfPixelsByPage: resolutions,
          imageDemandsByAsset: imageDemands,
          pin: widget.focusDocument == null,
        )
        .catchError((Object error) {
          if (mounted && signature == _resourceSignature) {
            // A failed request must not permanently suppress retries for this zoom.
            _resourceSignature = null;
            _failedMediaSignature = signature;
            _mediaRetryAfter = DateTime.now().add(const Duration(seconds: 2));
            showNotice(context, '底稿加载失败：$error');
          }
        });
  }

  void _scheduleFit({bool animate = false}) {
    _animateFit = _animateFit || animate;
    if (_fitScheduled) return;
    _fitScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _fitScheduled = false;
      if (!mounted) return;
      if (_activePageId != null) cancel();
      final saved = _scratchpad ? _scratchpadViews[editor.page.id] : null;
      if (saved != null) {
        _stopViewAnimation();
        _stopNavigationRotation();
        _viewStart = viewport.snapshot;
        _viewEnd = ViewportSnapshot(
          saved.view.translation +
              viewportSize.center(Offset.zero) -
              saved.size.center(Offset.zero),
          saved.view.scale,
          saved.view.rotation,
        );
        viewport.snap.reset();
        _viewAnimation.forward(from: 0);
      } else {
        _fit(animate: _animateFit);
      }
      _animateFit = false;
    });
  }

  bool _matchesWidthFit(Size view, double width, Offset origin) =>
      viewport.rotation.abs() < 1e-8 &&
      (viewport.scale - view.width / width).abs() < 1e-6 &&
      viewport.documentToScreen(origin).dx.abs() < 1e-4;

  void _preserveViewportOnResize(Size oldSize, Size newSize) {
    // Keep the width-fit view responsive to a side panel or orientation change.
    // A user's zoom/rotation/pan is otherwise preserved, never reset to fit.
    final page = editor.page.size;
    if (_matchesWidthFit(oldSize, page.width, _pageOffset)) {
      final top = viewport.screenToDocument(Offset.zero);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _stopViewAnimation();
        _stopNavigationRotation();
        cancel();
        final scale = (viewportSize.width / page.width).clamp(
          viewport.minScale,
          viewport.maxScale,
        );
        _fitting = true;
        viewport.setTransform(
          scale: scale,
          rotation: 0,
          translation: Offset(-_pageOffset.dx * scale, -top.dy * scale),
        );
        _fitting = false;
      });
      return;
    }
    _resizeDelta += newSize.center(Offset.zero) - oldSize.center(Offset.zero);
    if (_resizeScheduled) return;
    _resizeScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _resizeScheduled = false;
      final delta = _resizeDelta;
      _resizeDelta = Offset.zero;
      if (!mounted) return;
      _stopViewAnimation();
      _stopNavigationRotation();
      if (coordinator.hasActiveTransaction ||
          coordinator.fingerState != FingerState.idle ||
          editor.hasTransaction) {
        cancel();
      }
      _fitting = true;
      viewport.pan(delta);
      _fitting = false;
    });
  }

  void _animateViewport() {
    final start = _viewStart, end = _viewEnd;
    if (start == null || end == null) return;
    final t = Curves.easeInOutCubic.transform(_viewAnimation.value);
    _fitting = true;
    viewport.setTransform(
      scale: start.scale + (end.scale - start.scale) * t,
      rotation: start.rotation + (end.rotation - start.rotation) * t,
      translation: Offset.lerp(start.translation, end.translation, t),
    );
    _fitting = false;
  }

  void _stopViewAnimation() {
    _viewAnimation.stop();
    _translatingPage = false;
  }

  void _translateToPage(Offset previousOffset) {
    // Continue visually from this frame, but advance the previous destination
    // so repeated page commands cannot lose the unfinished part of a move.
    final base = _translatingPage && _viewAnimation.isAnimating
        ? _viewEnd!
        : viewport.snapshot;
    final target = ViewportSnapshot(
      base.translation +
          rotateOffset(
            (previousOffset - _pageOffset) * base.scale,
            base.rotation,
          ),
      base.scale,
      base.rotation,
    );
    _stopViewAnimation();
    _stopNavigationRotation();
    _rotationIsolating = false;
    _rotationAnimation.value = 0;
    _rotationPages = null;
    _viewStart = viewport.snapshot;
    _viewEnd = target;

    _translatingPage = true;
    _viewAnimation.duration = const Duration(milliseconds: 220);
    _viewAnimation.forward(from: 0);
  }

  void _fit({bool animate = false}) {
    if (viewportSize.isEmpty) return;
    _stopNavigationRotation();
    if (widget.focusDocument case final focus?) {
      viewport.setTransform(
        scale: 2.5,
        rotation: 0,
        translation:
            Offset(viewportSize.width / 2, viewportSize.height / 2) -
            focus * 2.5,
      );
    } else {
      final page = editor.page.size;
      // A scratch page starts centered and fully visible. The continuous
      // notebook retains its existing width-fit and pan/scroll behavior.
      final scale =
          (_scratchpad
                  ? math.min(
                      math.max(1, viewportSize.width - 64) / page.width,
                      math.max(1, viewportSize.height - 64) / page.height,
                    )
                  : viewportSize.width / page.width)
              .clamp(viewport.minScale, viewport.maxScale);
      final target = ViewportSnapshot(
        Offset(
              (viewportSize.width - page.width * scale) / 2,
              _scratchpad ? (viewportSize.height - page.height * scale) / 2 : 0,
            ) -
            _pageOffset * scale,
        scale,
        0,
      );
      _stopViewAnimation();
      _viewStart = viewport.snapshot;
      _viewEnd = target;
      viewport.snap.reset();
      if (animate) {
        _viewAnimation.duration = const Duration(milliseconds: 220);
        _viewAnimation.forward(from: 0);
      } else {
        _fitting = true;
        viewport.setTransform(
          translation: target.translation,
          scale: target.scale,
          rotation: target.rotation,
        );
        _fitting = false;
      }
    }
  }

  void fit() {
    _finishPageReorder();
    cancel();
    _fit(animate: true);
  }

  /// Reveal a paper-local search target without leaving the continuous canvas
  /// or resetting the user's zoom/rotation.
  void revealPageRect(Rect rect) {
    if (viewportSize.isEmpty) return;
    _finishPageReorder();
    _stopViewAnimation();
    _stopNavigationRotation();
    final start = viewport.snapshot;
    final center = rect.center + _pageOffset;
    _viewStart = start;
    _viewEnd = ViewportSnapshot(
      viewportSize.center(Offset.zero) -
          rotateOffset(center * start.scale, start.rotation),
      start.scale,
      start.rotation,
    );
    _translatingPage = true;
    _viewAnimation.duration = const Duration(milliseconds: 220);
    _viewAnimation.forward(from: 0);
  }

  void animateActualSize() {
    if (viewportSize.isEmpty) return;
    _finishPageReorder();
    _stopViewAnimation();
    _stopNavigationRotation();
    final start = viewport.snapshot;
    final scale = 1.0.clamp(viewport.minScale, viewport.maxScale);
    if (start.scale == scale) return;
    final anchor = viewportSize.center(Offset.zero);
    final documentAnchor = start.screenToDocument(anchor);
    final target = ViewportSnapshot(
      anchor - rotateOffset(documentAnchor * scale, start.rotation),
      scale,
      start.rotation,
    );

    _viewStart = start;
    _viewEnd = target;
    _viewAnimation.duration = const Duration(milliseconds: 220);
    _viewAnimation.forward(from: 0);
  }

  void cancel() {
    _invalidatePencilHistory();
    _stopNavigationRotation();
    _auditTouches.clear();
    _retainFrame(null);
    coordinator.cancelAll();
    editor.cancelTransaction();
    _clearGesture();
    _finishHandle();
  }

  void _scheduleShapeHold() {
    _shapeHoldTimer?.cancel();
    _preview.setShape(null);
    if (widget.settings['shapeAssist'] == false ||
        _preview.tool != InputTool.pen) {
      return;
    }
    final pageId = _activePageId;
    _shapeHoldTimer = Timer(const Duration(milliseconds: 400), () {
      if (!mounted ||
          pageId == null ||
          _activePageId != pageId ||
          widget.settings['shapeAssist'] == false ||
          !coordinator.hasActiveTransaction) {
        return;
      }
      // Do not regularize a stroke spanning page gaps into one un-clipped shape.
      if (_preview.points.any(
        (p) => !(Offset.zero & editor.page.size).contains(p.offset),
      )) {
        return;
      }
      final brush = _strokeBrush ?? widget.brush;
      _preview.setShape(
        recognizeHeldShape(
          _preview.points,
          holdStartTime: _lastMoveMicros / 1000,
          color: brush.color,
          width: brush.width,
        )?.copyWith(opacity: brush.opacity),
      );
    });
  }

  void _clearGesture({bool keepBlankSelection = false}) {
    _lassoMagnifierPosition.value = null;
    if (!keepBlankSelection) _blankSelection = null;
    _adaptiveEraser.reset();
    _adaptiveEraseActive = false;
    _eraserIdleTimer?.cancel();
    _eraserAnimation.stop();
    _preview.eraserRadius = null;
    _shapeHoldTimer?.cancel();
    _activePageId = null;
    _strokeBrush = null;
    _dragStart = null;
    _selectionMoveSnap.reset();
    _selectionMoveAdmitted = false;
    _gestureText = null;
    _lassoDragAdmitted = false;
    _lastSignificantMove = null;
    _releaseMicros = null;
    _preview.clear();
  }

  @override
  void dispose() {
    _invalidatePencilHistory();
    _eraserIdleTimer?.cancel();
    _eraserAnimation.dispose();
    _clearScribbleFade();
    _scribbleFade.dispose();
    _removeBrowserWheelZoom();
    _browserPenInput.dispose();
    _mediaResolutionTimer?.cancel();
    _rasterSettleTimer?.cancel();
    _shapeHoldTimer?.cancel();
    SchedulerBinding.instance.removeTimingsCallback(_auditFrame);
    _audit.detach(_auditCanvas);
    _auditTouches.clear();
    _canvases[editor]?.remove(this);
    if (_canvases[editor]?.isEmpty ?? false) _canvases.remove(editor);
    editor.removeListener(_editorChanged);
    viewport.removeListener(_viewportChanged);
    _detachNavigation(coordinator);
    _navigationRotationTicker.dispose();
    _viewAnimation.dispose();
    _pageReorderAnimation.dispose();
    _rotationAnimation.dispose();
    if (widget.focusDocument == null) widget.media.unpinPage();
    _cache.dispose();
    _inkRasters.dispose();
    _waitingInk.dispose();
    _preview.dispose();
    _lassoMagnifierPosition.dispose();
    super.dispose();
  }

  InkPoint _ink(PointerSample sample) => InkPoint(
    sample.position.dx,
    sample.position.dy,
    time: sample.timeStamp.inMicroseconds / 1000,
    pressure: sample.pressure,
    tilt: sample.tilt,
    orientation: sample.orientation,
  );

  void handleAction(GestureAction action) {
    if (action.kind == GestureActionKind.update) {
      _handleAction(action);
      return;
    }
    final before = editor.page.objects.length;
    var completed = false;
    try {
      _handleAction(action);
      completed = true;
    } finally {
      _audit.inputBoundary(
        _auditCanvas,
        phase: 'action-${action.kind.name}',
        device: action.device.name,
        tool: action.tool.name,
        samples: action.samples.length,
        objectsBefore: before,
        objectsAfter: editor.page.objects.length,
        handlerCompleted: completed,
        pointer: action.sample?.pointer,
        eventMicros: action.sample?.timeStamp.inMicroseconds,
      );
    }
  }

  void _rejectAction(GestureAction action, String reason) {
    _audit.inputBoundary(
      _auditCanvas,
      phase: 'action-rejected',
      device: action.device.name,
      tool: action.tool.name,
      pointer: action.sample?.pointer,
      eventMicros: action.sample?.timeStamp.inMicroseconds,
      rejectionReason: reason,
    );
  }

  void _handleAction(GestureAction action) {
    if (!mounted) {
      _rejectAction(action, 'unmounted');
      return;
    }
    if (_continuous && action.samples.isNotEmpty) {
      action = GestureAction(
        kind: action.kind,
        tool: action.tool,
        device: action.device,
        delta: action.delta,
        samples: action.samples
            .map((sample) => sample.at(sample.position - _pageOffset))
            .toList(),
      );
    }
    switch (action.kind) {
      case GestureActionKind.undo:
        _retainFrame(null);
        _clearGesture();
        _finishHandle();
        editor.undo();
        return;
      case GestureActionKind.redo:
        _retainFrame(null);
        _clearGesture();
        _finishHandle();
        editor.redo();
        return;
      case GestureActionKind.cancel:
        if (_pencilCapture != null) _invalidatePencilHistory();
        _retainFrame(null);
        _cancelGestureTransaction();
        _clearGesture();
        _finishHandle();
        return;
      case GestureActionKind.begin:
        if (editor.hasTransaction) editor.cancelTransaction();
        final origin = action.sample?.position;
        if (origin != null && _pageAcceptsInput(editor.pageIndex)) {
          _clearBlankSelection(origin, reversible: true);
        }
        // Lasso geometry may start in the visible desk/gutter around the paper.
        // Keep the complete polygon; only selectable page objects are queried.
        if (origin == null ||
            !_pageAcceptsInput(editor.pageIndex) ||
            (action.tool != InputTool.lasso &&
                _handle == null &&
                !(Offset.zero & editor.page.size).contains(origin))) {
          _rejectAction(action, 'invalid-origin-or-page');
          // A desk/gutter click may dismiss a selection without drawing on
          // paper. Retain its reversible state until release or cancellation.
          _clearGesture(keepBlankSelection: true);
          return;
        }
        _adaptiveEraser.reset();
        _eraserIdleTimer?.cancel();
        _eraserAnimation.stop();
        _eraserStartRadius = _eraserTargetRadius = _baseEraserRadius;
        _adaptiveEraseActive =
            action.tool == InputTool.eraser &&
            (action.device == InputDevice.touch ||
                action.device == InputDevice.stylus) &&
            featureEnabled(widget.settings, 'adaptiveEraser');
        if (_adaptiveEraseActive && action.sample != null) {
          _adaptiveEraser.add(
            action.sample!.position * viewport.scale,
            action.sample!.timeStamp,
          );
          _scheduleEraserIdle();
        }
        _preview.clear();
        _preview.eraserRadius = _baseEraserRadius;
        _preview.tool = action.tool;
        _strokeBrush = widget.brush.copyWith(inkVersion: currentInkVersion);
        _preview.brush = _strokeBrush!;
        _activePageId = editor.page.id;
        _lastSignificantMove = action.sample?.position;
        _lastMoveMicros = action.sample?.timeStamp.inMicroseconds ?? 0;
        _releaseMicros = null;
        _gestureFrame = _currentFrame;
        _gestureEdgeFrame = _edgeResizeFrame;
        _gestureText = _selectedText;
        if (action.tool == InputTool.lasso) _retainFrame(null);
        _dragStart = action.sample?.position;
        _selectionMoveAdmitted = false;
        _selectionMoveSnap.begin(action.sample?.timeStamp ?? Duration.zero);
        if (action.tool == InputTool.move || action.tool == InputTool.eraser) {
          editor.beginTransaction(
            action.tool == InputTool.move ? '变换对象' : '擦除笔迹',
          );
        }
        if (action.sample case final sample?) _preview.add(_ink(sample));
        _scheduleShapeHold();
        if (action.tool == InputTool.eraser) {
          _erase(action.samples.map((s) => s.position).toList());
        }
        _updateLassoMagnifier(action);
        return;
      case GestureActionKind.update:
        if (action.sample == null || _activePageId != editor.page.id) return;
        final sample = action.sample!;
        final previous = _preview.points.lastOrNull?.offset;
        if (_adaptiveEraseActive) {
          _adaptiveEraser.add(
            sample.position * viewport.scale,
            sample.timeStamp,
            maximum: eraserMaxMultiplier(widget.settings),
          );
          _targetEraserRadius(_baseEraserRadius * _adaptiveEraser.multiplier);
          _scheduleEraserIdle();
        }
        final capture = _pencilCapture;
        if (capture == null) {
          _preview.add(_ink(sample));
        } else {
          _preview.addObserved(_ink(sample));
        }
        if (capture != null) _requestLiveInk(capture);
        if (_lastSignificantMove == null ||
            (sample.position - _lastSignificantMove!).distance >
                _shapeHoldTolerance / viewport.scale) {
          _lastSignificantMove = sample.position;
          _lastMoveMicros = sample.timeStamp.inMicroseconds;
          _scheduleShapeHold();
        }
        if (action.tool == InputTool.eraser) {
          _erase([?previous, sample.position]);
        }
        if (action.tool == InputTool.move) {
          if (_restoreTool == InputTool.lasso && !_lassoDragAdmitted) {
            _lassoDragAdmitted =
                (sample.position - (_dragStart ?? sample.position)).distance *
                    viewport.scale >
                coordinator.tapSlop;
            if (!_lassoDragAdmitted) return;
          }
          _moveSelection(sample.position, sample.timeStamp);
        }
        _updateLassoMagnifier(action);
        return;
      case GestureActionKind.commit:
        if (_activePageId != editor.page.id) {
          _rejectAction(action, 'inactive-or-changed-page');
          if (_activePageId != null) {
            _cancelGestureTransaction();
          } else {
            editor.cancelTransaction();
          }
          _clearGesture();
          _finishHandle();
          return;
        }
        if ((action.tool == InputTool.lasso ||
                (action.tool == InputTool.move &&
                    _restoreTool == InputTool.lasso)) &&
            _isLassoTap(action.samples)) {
          if (action.tool == InputTool.move) editor.cancelTransaction();
          _selectLassoPoint(action.samples.last.position);
          _clearGesture();
          _finishHandle();
          return;
        }
        final points = action.samples.map(_ink).toList();
        final endMicros = math.max(
          _releaseMicros ?? 0,
          action.sample?.timeStamp.inMicroseconds ?? 0,
        );
        if (_usingCompletePencilHistory && points.isNotEmpty) {
          // Sparse Flutter preview can miss a loop or movement before a hold.
          // Re-evaluate both the hold and shape from the authoritative path.
          _preview.setShape(null);
          var anchor = points.first.offset;
          _lastMoveMicros = (points.first.time * 1000).round();
          for (final point in points.skip(1)) {
            if ((point.offset - anchor).distance >
                _shapeHoldTolerance / viewport.scale) {
              anchor = point.offset;
              _lastMoveMicros = (point.time * 1000).round();
            }
          }
        }
        if (action.tool == InputTool.pen && points.isNotEmpty) {
          final global = points.map((p) => p.translated(_pageOffset)).toList();
          final fragments = _continuous
              ? _layout.splitInk(global, allowedPageIds: _rotationPages)
              : null;
          // Intent belongs to the whole input gesture. Page clipping controls
          // where it may edit ink, never which reversals the classifier sees.
          if (!_tryScribbleErase(points, action.device, fragments: fragments)) {
            if (fragments != null &&
                (fragments.length != 1 ||
                    fragments[editor.pageIndex]?.length != 1)) {
              editor.addInkAcrossPages(fragments, _strokeBrush ?? widget.brush);
            } else {
              final clipped = fragments?[editor.pageIndex]?.single ?? points;
              _commitInk(clipped, endMicros - _lastMoveMicros);
            }
          }
        } else if (action.tool == InputTool.lasso) {
          if (_continuous) {
            editor.selectLassoAcrossPages(
              points.map((p) => p.offset + _pageOffset).toList(),
              allowedPageIds: _rotationPages,
            );
          } else {
            editor.selectLasso(points.map((p) => p.offset).toList());
          }
        } else if (action.tool == InputTool.eraser ||
            action.tool == InputTool.move) {
          editor.commitTransaction();
        }
        _clearGesture();
        _finishHandle();
        return;
      case GestureActionKind.tap:
        final point = action.sample?.position;
        if (point != null && _pageAcceptsInput(editor.pageIndex)) {
          _clearBlankSelection(point);
        }
        if (point == null ||
            !_pageAcceptsInput(editor.pageIndex) ||
            (action.tool != InputTool.lasso &&
                !(Offset.zero & editor.page.size).contains(point))) {
          _rejectAction(action, 'invalid-tap-or-page');
          _clearGesture();
          _finishHandle();
          return;
        }
        if (action.tool == InputTool.lasso ||
            (action.tool == InputTool.move &&
                _restoreTool == InputTool.lasso)) {
          _selectLassoPoint(point);
        } else if (action.tool == InputTool.pen) {
          editor.addInk([_ink(action.sample!)], widget.brush);
        } else if (action.tool == InputTool.eraser) {
          _erase([point]);
        }
        _clearGesture();
        _finishHandle();
        return;
    }
  }

  void _updateLassoMagnifier(GestureAction action) {
    final point = action.sample?.position;
    final lasso =
        action.tool == InputTool.lasso ||
        (action.tool == InputTool.move &&
            _restoreTool == InputTool.lasso &&
            _lassoDragAdmitted);
    _lassoMagnifierPosition.value =
        action.device == InputDevice.touch && lasso && point != null
        ? pageToScreen(point)
        : null;
  }

  bool _isLassoTap(List<PointerSample> samples) =>
      samples.isNotEmpty &&
      samples.last.timeStamp - samples.first.timeStamp <=
          coordinator.tapTimeout &&
      samples.every(
        (p) =>
            (p.position - samples.first.position).distance * viewport.scale <=
            coordinator.tapSlop,
      );

  void _selectLassoPoint(Offset point) {
    _retainFrame(null);
    if (_continuous) {
      editor.selectAtAcrossPages(
        point + _pageOffset,
        tolerance: 8 / viewport.scale,
        allowedPageIds: _rotationPages,
      );
    } else {
      editor.selectAt(point, tolerance: 8 / viewport.scale);
    }
  }

  void _clearBlankSelection(Offset point, {bool reversible = false}) {
    if (!editor.hasSelection || _handle != null) return;
    final editable = _editableSelectionFrame;
    if (editable != null) {
      final tolerance = 8 / viewport.scale;
      if (editable.contains(point, tolerance: tolerance)) return;
      final hit = _continuous
          ? editor.objectAtAcrossPages(
              point + _pageOffset,
              tolerance: tolerance,
              allowedPageIds: _rotationPages,
            )
          : editor.objectAt(point, tolerance: tolerance);
      if (hit != null && !hit.locked) return;
    }
    final ids = editor.selectionByPage;
    final frame = _currentFrame;
    editor.clearSelection();
    _retainFrame(null);
    if (reversible) {
      _blankSelection = (
        pageId: editor.page.id,
        ids: ids,
        revision: editor.selectionRevision,
        frame: frame,
      );
    }
  }

  void _cancelGestureTransaction() {
    final saved = _blankSelection;
    // Eraser rollback restores its complete transaction snapshot, including
    // selection. Capture a later explicit selection before that restoration.
    final explicit =
        saved != null &&
        editor.hasTransaction &&
        editor.page.id == saved.pageId &&
        editor.selectionRevision != saved.revision;
    final explicitIds = explicit ? editor.selectionByPage : null;
    final explicitFrame = explicit ? _currentFrame : null;
    editor.cancelTransaction();
    if (explicitIds != null && editor.page.id == saved!.pageId) {
      editor.restoreSelection(explicitIds);
      _retainFrame(explicitFrame);
    }
    _blankSelection = null;
    // A new page/explicit selection wins over an interrupted preview.
    if (saved == null ||
        editor.page.id != saved.pageId ||
        editor.selectionRevision != saved.revision ||
        editor.hasSelection) {
      return;
    }
    editor.restoreSelection(saved.ids);
    _retainFrame(saved.frame);
  }

  bool _tryScribbleErase(
    List<InkPoint> points,
    InputDevice device, {
    Map<int, List<List<InkPoint>>>? fragments,
  }) {
    if ((device != InputDevice.stylus && device != InputDevice.touch) ||
        _forceObservedInk ||
        !featureEnabled(widget.settings, 'smartErase') ||
        widget.recognizer == null ||
        points.isEmpty) {
      return false;
    }
    return _audit.operation(
      _auditCanvas,
      GestureAuditOperation.scribblePipeline,
      objectCount: () =>
          editor.notebook.pages.fold(0, (n, p) => n + p.objects.length),
      samples: points.length,
      run: () => _runScribbleErase(points, fragments: fragments),
    );
  }

  bool _runScribbleErase(
    List<InkPoint> points, {
    Map<int, List<List<InkPoint>>>? fragments,
  }) {
    final path = points.map((p) => p.offset).toList();
    final pagePaths = fragments == null
        ? {
            editor.pageIndex: [path],
          }
        : {
            for (final entry in fragments.entries)
              entry.key: entry.value
                  .map((part) => part.map((p) => p.offset).toList())
                  .toList(),
          };
    final hasTarget = pagePaths.entries.any((entry) {
      final page = editor.notebook.pages[entry.key];
      return entry.value.any((part) {
        if (part.isEmpty) return false;
        final bounds = boundsOfPoints(part).inflate(10);
        final ids = entry.key == editor.pageIndex
            ? editor.spatialIndex.query(bounds)
            : null;
        if (ids != null && ids.isEmpty) return false;
        return page.objects.any(
          (object) =>
              object.type == ObjectType.ink &&
              !object.locked &&
              (ids == null || ids.contains(object.id)) &&
              objectBounds(object).overlaps(bounds),
        );
      });
    });
    final sensitivity = resolveScribbleSensitivity(
      widget.settings['scribbleSensitivity'],
    );
    final result = _audit.operation(
      _auditCanvas,
      GestureAuditOperation.scribbleIntent,
      objectCount: () => editor.page.objects.length,
      samples: path.length,
      run: () => widget.recognizer!.classify(
        path,
        hasInkTargets: hasTarget,
        durationMs: points.last.time - points.first.time,
        sensitivity: sensitivity,
        hasOpposingInkContact: (axis) => hasOpposingScribbleInkContact([
          for (final entry in pagePaths.entries)
            ScribbleContactPage(
              clip: Offset.zero & editor.notebook.pages[entry.key].size,
              fragments: entry.value,
              objects: editor.notebook.pages[entry.key].objects,
            ),
        ], axis),
        repeatedBodyContext: () => [
          for (final entry in pagePaths.entries)
            ScribbleRepeatPage(
              clip: Offset.zero & editor.notebook.pages[entry.key].size,
              offset: _continuous
                  ? _layout.offsetOf(entry.key) - _pageOffset
                  : Offset.zero,
              objects: editor.notebook.pages[entry.key].objects,
            ),
        ],
      ),
    );
    if (!result.isErase) return false;
    final before = editor.notebook.pages;
    final sourceIndex = editor.pageIndex;
    final brush = _strokeBrush ?? widget.brush;
    final changed = _audit.operation(
      _auditCanvas,
      GestureAuditOperation.scribbleErase,
      objectCount: () =>
          editor.notebook.pages.fold(0, (n, p) => n + p.objects.length),
      samples: path.length,
      run: () =>
          pagePaths.length == 1 && pagePaths[editor.pageIndex]?.length == 1
          ? editor.eraseScribble(pagePaths[editor.pageIndex]!.single)
          : editor.eraseScribbleAcrossPages(pagePaths),
    );
    if (changed) {
      _showScribbleFade(
        before,
        fragments ??
            {
              sourceIndex: [points],
            },
        brush,
      );
    }
    return changed;
  }

  void _clearScribbleFade() {
    _scribbleFade.stop();
    _scribblePatches = const {};
    for (final picture in _scribblePictures.values) {
      picture.dispose();
    }
    _scribblePictures.clear();
  }

  void _showScribbleFade(
    List<NotePage> before,
    Map<int, List<List<InkPoint>>> gesture,
    BrushPreset brush,
  ) {
    final canvases = _canvases[editor]!.where((view) => view.mounted);
    if (canvases.isEmpty) return;
    final patches = <String, ScribbleFadePatch>{};
    final after = {for (final page in editor.notebook.pages) page.id: page};
    for (var index = 0; index < before.length; index++) {
      final old = before[index];
      final next = after[old.id];
      if (next == null) continue;
      final patch = ScribbleFadePatch.fromEdit(
        old,
        next,
        gesture[index] ?? const [],
        brush,
      );
      if (patch != null) patches[old.id] = patch;
    }
    if (patches.isEmpty) return;
    for (final view in canvases) {
      view.setState(() {
        view._clearScribbleFade();
        for (final patch in patches.values) {
          final picture = view._paperKeys[patch.before.id]?.currentState
              ?.captureBeforeEdit(patch.before, patch.bounds);
          if (picture != null) {
            view._scribblePictures[patch.before.id] = picture;
          }
        }
        view._scribblePatches = patches;
      });
      view._scribbleFade.forward(from: 0);
    }
  }

  void _commitInk(List<InkPoint> points, int holdMicros) {
    if (_forceObservedInk) {
      editor.addInk(points, _strokeBrush ?? widget.brush);
      return;
    }
    final brush = _strokeBrush ?? widget.brush;
    NoteObject? shape;
    if (widget.settings['shapeAssist'] != false &&
        (_preview.shape != null || holdMicros >= 400000)) {
      shape =
          _preview.shape ??
          recognizeHeldShape(
            points,
            holdStartTime: _lastMoveMicros / 1000,
            color: brush.color,
            width: brush.width,
          );
    }
    if (shape != null) {
      // Two history entries let one undo restore the user's original trajectory.
      final ink = editor.addInk(points, brush);
      editor.updatePage(
        editor.page.copyWith(
          objects: [
            for (final object in editor.page.objects)
              if (object.id == ink.id)
                shape.copyWith(opacity: brush.opacity)
              else
                object,
          ],
        ),
        label: '规整图形',
      );
    } else {
      editor.addInk(points, brush);
    }
  }

  void _moveSelection(Offset position, Duration time) {
    if (_handle != null && _handleBounds != null && _dragStart != null) {
      final center = _handleBounds!.center;
      if (_handle == 'rotate') {
        final start = _dragStart! - center, end = position - center;
        final rotation =
            math.atan2(end.dy, end.dx) - math.atan2(start.dy, start.dx);
        _transformHandle(rotation: rotation, pivot: center);
        _retainFrame(_gestureFrame?.transformed(rotation: rotation));
      } else if (_gestureText case final text?) {
        final frame = _gestureFrame!;
        final handle = _handle!;
        final origin = frame.localVector(_dragStart! - frame.rect.center);
        final delta = frame.localVector(position - _dragStart!);
        final side = Offset(
          handle == 'scaleY' ? 0 : origin.dx.sign,
          handle == 'scaleX' ? 0 : origin.dy.sign,
        );
        _resizeTextBox(text, delta, side);
      } else if ((_handle == 'scaleX' || _handle == 'scaleY') &&
          _gestureEdgeFrame != null) {
        final shape = _gestureEdgeFrame!;
        final start = shape.localVector(_dragStart! - shape.rect.center);
        final end = shape.localVector(position - shape.rect.center);
        final x = _handle == 'scaleX';
        final initial = x ? start.dx : start.dy;
        if (initial.abs() < 0.01) return;
        final extent = x ? shape.rect.width : shape.rect.height;
        final movement =
            (x ? end.dx - start.dx : end.dy - start.dy) * initial.sign;
        final opposite = x
            ? Offset(-initial.sign * extent / 2, 0)
            : Offset(0, -initial.sign * extent / 2);
        final pivot =
            shape.rect.center +
            Offset(
              opposite.dx * math.cos(shape.angle) -
                  opposite.dy * math.sin(shape.angle),
              opposite.dx * math.sin(shape.angle) +
                  opposite.dy * math.cos(shape.angle),
            );
        final ratio = _boundedScale(
          1 + movement / math.max(.01, extent),
          axis: _handle,
        );
        _transformHandle(
          scaleX: x ? ratio : 1,
          scaleY: x ? 1 : ratio,
          pivot: pivot,
          axisRotation: shape.angle,
        );
        final object = editor.selectedObjects.single;
        final angle = _gestureFrame?.angle ?? 0;
        _retainFrame(
          SelectionFrame(
            objectBounds(object.copyWith(rotation: object.rotation - angle)),
            angle,
          ),
        );
      } else {
        final frame = _gestureFrame ?? SelectionFrame(_handleBounds!);
        final corners = frame.corners;
        var nearest = 0;
        for (var i = 1; i < corners.length; i++) {
          if ((corners[i] - _dragStart!).distanceSquared <
              (corners[nearest] - _dragStart!).distanceSquared) {
            nearest = i;
          }
        }
        final pivot = corners[(nearest + 2) % 4];
        final diagonal = corners[nearest] - pivot;
        final movement = position - _dragStart!;
        final scale = _boundedScale(
          1 +
              (movement.dx * diagonal.dx + movement.dy * diagonal.dy) /
                  math.max(.01, diagonal.distanceSquared),
        );
        _transformHandle(scale: scale, pivot: pivot);
        _retainFrame(
          frame.transformed(
            scale: scale,
            delta:
                pivot + (frame.rect.center - pivot) * scale - frame.rect.center,
          ),
        );
      }
      return;
    }
    final delta = position - (_dragStart ?? position);
    _selectionMoveAdmitted =
        _selectionMoveAdmitted ||
        delta.distance * viewport.scale > coordinator.tapSlop;
    _moveSelectionOffset(delta, time: time, allowMove: _selectionMoveAdmitted);
  }

  void _moveSelectionOffset(
    Offset delta, {
    Duration? time,
    bool allowMove = true,
  }) {
    if (widget.settings['objectSnap'] != false) {
      final selected = editor.transactionObjects.where((o) => !o.locked);
      final bounds = selectionBoundsOf(selected);
      if (bounds != null) {
        if (time != null) {
          delta = _selectionMoveSnap.update(
            delta: delta,
            center: bounds.center,
            scale: viewport.scale,
            time: time,
          );
        } else {
          // External placement has no motion stream; keep its positional snap
          // without borrowing intent from an earlier canvas gesture.
          final point = bounds.center + delta, threshold = 6 / viewport.scale;
          final x = (point.dx / 24).round() * 24.0,
              y = (point.dy / 24).round() * 24.0;
          if ((point.dx - x).abs() < threshold) {
            delta += Offset(x - point.dx, 0);
          }
          if ((point.dy - y).abs() < threshold) {
            delta += Offset(0, y - point.dy);
          }
        }
      }
    }
    if (!allowMove) return;
    if (_continuous) {
      editor.moveSelectionAcrossPages(delta, gap: _layout.gap);
    } else {
      editor.transformSelection(delta: delta, fromTransactionStart: true);
    }
    _retainFrame(
      _canTransformSelection ? _gestureFrame?.transformed(delta: delta) : null,
    );
  }

  void _resizeTextBox(NoteObject text, Offset delta, Offset side) {
    // Resize the local layout box instead of stretching glyphs. Keep the
    // opposite edge (or corner) fixed, including for rotated/mirrored text.
    final sx = text.scaleX.abs(), sy = text.scaleY.abs();
    final width = (text.width + side.dx * delta.dx / sx).clamp(
      math.min(1, text.width).toDouble(),
      1000000.0,
    );
    final height = (text.height + side.dy * delta.dy / sy).clamp(
      math.min(1, text.height).toDouble(),
      1000000.0,
    );
    final shift = Offset(
      side.dx * (width - text.width) * sx / 2,
      side.dy * (height - text.height) * sy / 2,
    );
    final center = text.center + rotateOffset(shift, text.rotation);
    editor.updateObjects([
      text.copyWith(
        width: width,
        height: height,
        position: center - Offset(width / 2, height / 2),
      ),
    ], label: '调整文本框');
    _retainFrame(_edgeResizeFrame);
  }

  void _erase(List<Offset> path) {
    _audit.operation(
      _auditCanvas,
      widget.settings['eraserMode'] == 'whole'
          ? GestureAuditOperation.wholeErase
          : GestureAuditOperation.partialErase,
      objectCount: () =>
          editor.notebook.pages.fold(0, (n, p) => n + p.objects.length),
      samples: path.length,
      run: () => _performErase(path),
    );
  }

  void _performErase(List<Offset> path) {
    final radius = _effectiveEraserRadius;
    final whole = widget.settings['eraserMode'] == 'whole';
    if (_continuous) {
      final fragments = _layout.splitInk(
        path
            .map(
              (point) => InkPoint(
                point.dx + _pageOffset.dx,
                point.dy + _pageOffset.dy,
              ),
            )
            .toList(),
        allowedPageIds: _rotationPages,
      );
      editor.eraseAcrossPages(
        {
          for (final entry in fragments.entries)
            entry.key: entry.value
                .map((part) => part.map((p) => p.offset).toList())
                .toList(),
        },
        radius: radius,
        wholeStroke: whole,
      );
    } else {
      editor.erase(path, radius: radius, wholeStroke: whole);
    }
  }

  PointerSample _routedSample(PointerEvent event, _PencilCapture? capture) {
    final point = sample(event);
    if (capture == null || !capture.freezeFlutter) return point;
    // Queued proxy events use the same frozen frame as their native history.
    // Reproject to the current screen once; the coordinator owns document space.
    return point.copyWith(
      position: viewport.documentToScreen(
        capture.view.screenToDocument(point.position),
      ),
      orientation: point.orientation - capture.rotation + viewport.rotation,
    );
  }

  PointerSample sample(PointerEvent event) {
    final penAngles = _browserPenInput.match(event);
    return PointerSample(
      pointer: event.pointer,
      position: event.localPosition,
      timeStamp: event.timeStamp,
      device: switch (event.kind) {
        PointerDeviceKind.stylus ||
        PointerDeviceKind.invertedStylus => InputDevice.stylus,
        PointerDeviceKind.mouse => InputDevice.mouse,
        _ => InputDevice.touch,
      },
      pressure: event.pressureMax > event.pressureMin
          ? ((event.pressure - event.pressureMin) /
                    (event.pressureMax - event.pressureMin))
                .clamp(0, 1)
          : 0.5,
      tilt: penAngles?.tilt ?? event.tilt,
      orientation: penAngles?.orientation ?? event.orientation,
      radius: event.radiusMajor,
      buttons: event.buttons,
    );
  }

  void _down(PointerDownEvent event, [_PencilCapture? earlyCapture]) {
    var completed = false;
    _audit.inputBoundary(
      _auditCanvas,
      phase: 'down',
      device: sample(event).device.name,
      pointer: event.pointer,
      eventMicros: event.timeStamp.inMicroseconds,
    );
    try {
      _handleDown(event, earlyCapture);
      completed = true;
    } finally {
      _audit.inputBoundary(
        _auditCanvas,
        phase: 'down-result',
        device: sample(event).device.name,
        pointer: event.pointer,
        handlerCompleted: completed,
        blocked: _blockedPointers.contains(event.pointer),
        ownsInput: coordinator.ownsPointer(event.pointer),
      );
    }
  }

  void _handleDown(PointerDownEvent event, _PencilCapture? earlyCapture) {
    if (event.kind == PointerDeviceKind.mouse &&
        event.buttons != kPrimaryMouseButton &&
        event.buttons != kSecondaryMouseButton &&
        event.buttons != kMiddleMouseButton) {
      return;
    }
    final keyboardOwner = Focus.maybeOf(context);
    if (keyboardOwner != null) {
      keyboardOwner.requestFocus();
    } else {
      FocusManager.instance.primaryFocus?.unfocus();
    }
    final pointer = _routedSample(event, earlyCapture);
    final firstPointer = _pointers.isEmpty;
    _pointers.add(pointer.pointer);
    final peers = (_canvases[editor] ?? const <NoteCanvasState>{})
        .where((canvas) => canvas != this)
        .toList();
    if (peers.any(
      (canvas) =>
          canvas.coordinator.isPencilDown ||
          (pointer.device == InputDevice.touch &&
              canvas.coordinator.fingerState != FingerState.idle),
    )) {
      // One document transaction owns all of its views. A second contact in
      // another view must not cancel a first view's preview or coordinate frame.
      // Contacts blocked here remain inert until their own complete release.
      _blockedPointers.add(pointer.pointer);
      return;
    }
    final acceptedNewInput =
        !coordinator.isPencilDown &&
        (pointer.device != InputDevice.touch ||
            (coordinator.fingerState == FingerState.idle &&
                pointer.radius < coordinator.palmRadius));
    if (acceptedNewInput) {
      _stopNavigationRotation();
      for (final peer in peers) {
        peer._stopNavigationRotation();
      }
    }
    if (pointer.device != InputDevice.touch) {
      for (final peer in peers) {
        if (peer.coordinator.hasActiveTransaction ||
            peer.coordinator.fingerState != FingerState.idle) {
          peer.cancel();
        }
      }
    }
    // Resolve Pencil takeover before borrowing a tool for the new selection
    // gesture. Otherwise the old finger cancellation restores over that tool.
    if (pointer.device != InputDevice.touch &&
        !coordinator.isPencilDown &&
        (coordinator.hasActiveTransaction ||
            coordinator.fingerState != FingerState.idle)) {
      coordinator.cancelAll();
      editor.cancelTransaction();
      _clearGesture();
      _finishHandle();
    }
    final validHandleContact =
        (firstPointer || pointer.device != InputDevice.touch) &&
        !coordinator.isPencilDown &&
        !(pointer.device == InputDevice.touch &&
            pointer.radius >= coordinator.palmRadius);
    final currentTool = coordinator.toolFor(pointer);
    if (validHandleContact) {
      // Hit-test an editing contact in the destination's coordinate system;
      // a pan may still take over at the displayed intermediate position.
      if (_translatingPage &&
          _viewAnimation.isAnimating &&
          currentTool != InputTool.move &&
          currentTool != InputTool.magnifier &&
          currentTool != InputTool.disabled) {
        _fitting = true;
        viewport.setTransform(translation: _viewEnd!.translation);
        _fitting = false;
      }
      _stopViewAnimation();
    }
    if (_continuous && validHandleContact) {
      final index = _layout.pageAt(viewport.screenToDocument(pointer.position));
      if (index != null && _pageAcceptsInput(index)) {
        _selectPageWithoutMoving(index);
      }
    }
    if (validHandleContact &&
        (pointer.device != InputDevice.mouse ||
            pointer.buttons == kPrimaryMouseButton) &&
        _pageAcceptsInput(editor.pageIndex) &&
        currentTool != InputTool.magnifier &&
        currentTool != InputTool.disabled &&
        // A one-stroke eraser must reach the ink, not grab the selection.
        (pointer.device == InputDevice.touch ||
            !coordinator.temporaryEraser.isTemporary)) {
      _handle = _selectionHandleAt(screenToPage(pointer.position));
      if (_handle != null) {
        _handleBounds = _handle == 'body' ? null : _currentFrame!.rect;
        _handleDevice = pointer.device;
        _restoreTool = currentTool;
        if (pointer.device == InputDevice.touch) {
          coordinator.selectFingerTool(InputTool.move);
        }
      }
    }
    _auditTouch(event, 'down');
    coordinator.handleDown(pointer, dragSelection: _handle != null);
    if (_pencilSamples.supported &&
        pointer.device == InputDevice.stylus &&
        coordinator.ownsPointer(pointer.pointer) &&
        _activePageId != null &&
        _preview.tool == InputTool.pen) {
      final capture = earlyCapture ?? _claimPencil(event);
      _discardPencilCapture(_pencilCapture);
      _pencilCapture = capture;
      _preview.syncNative(capture.live, _pageOffset);
      _requestLiveInk(capture);
    }
    if (coordinator.isSingleTouchNavigation) {
      _startAuditNavigation(singleTouch: true);
    }
    if (_handle != null &&
        (coordinator.fingerState == FingerState.multiPending ||
            coordinator.fingerState == FingerState.threeFingerPending ||
            coordinator.fingerState == FingerState.navigating)) {
      _finishHandle();
    }
  }

  void _up(PointerUpEvent event) {
    final capture = _pencilCapture;
    if (capture != null &&
        capture.pointer == event.pointer &&
        !coordinator.isStaleTerminal(event.pointer, event.timeStamp)) {
      _shapeHoldTimer?.cancel();
      final generation = _pencilReadGeneration;
      final pending = _finishPencilUp(event, capture, generation);
      _pendingPencilRead = pending;
      unawaited(
        pending.then<void>(
          (_) {
            if (!identical(_pendingPencilRead, pending)) return;
            _pendingPencilRead = null;
            while (_pendingPencilRead == null &&
                _pendingPointerCallbacks.isNotEmpty) {
              _pendingPointerCallbacks.removeFirst()();
            }
          },
          onError: (Object error, StackTrace stack) {
            _invalidatePencilHistory();
            FlutterError.reportError(
              FlutterErrorDetails(
                exception: error,
                stack: stack,
                library: 'Pencil input',
                context: ErrorDescription('while completing a Pencil stroke'),
              ),
            );
          },
        ),
      );
      return;
    }
    _finishPointerUp(event);
  }

  Future<void> _finishPencilUp(
    PointerUpEvent event,
    _PencilCapture capture,
    int generation,
  ) async {
    List<PointerSample>? complete;
    var cancelled = false;
    try {
      final history = await _readHistory(
        capture,
        event.timeStamp.inMicroseconds,
      );
      if (history != null && !capture.discarded) {
        cancelled = history.cancelled;
        if (!cancelled) {
          complete = history.toPointerSamples(
            pointer: event.pointer,
            toLocal: capture.toCurrentScreen,
            // Match position's frozen-down-view to current-screen reprojection
            // before the coordinator converts both back to document space.
            capturedRotation: capture.rotation,
            currentRotation: viewport.rotation,
          );
        }
      }
    } catch (error) {
      capture.error = error;
    } finally {
      _discardPencilCapture(capture);
    }
    if (!mounted ||
        generation != _pencilReadGeneration ||
        !identical(_pencilCapture, capture) ||
        !coordinator.ownsPointer(event.pointer)) {
      return;
    }
    _pencilCapture = null;
    if (cancelled) {
      _cancelPointer(
        PointerCancelEvent(
          pointer: event.pointer,
          timeStamp: event.timeStamp,
          kind: event.kind,
          position: event.position,
        ),
      );
    } else {
      _forceObservedInk = capture.error != null;
      _usingCompletePencilHistory = complete != null;
      try {
        _finishPointerUp(
          event,
          completeStylusSamples: complete,
          capture: capture,
        );
      } finally {
        _forceObservedInk = false;
        _usingCompletePencilHistory = false;
      }
      if (capture.error != null) {
        showNotice(context, '部分触控笔历史采样读取失败，已保留当前笔画。');
      }
    }
  }

  void _finishPointerUp(
    PointerUpEvent event, {
    List<PointerSample>? completeStylusSamples,
    _PencilCapture? capture,
  }) {
    _audit.inputBoundary(
      _auditCanvas,
      phase: 'up',
      device: sample(event).device.name,
      pointer: event.pointer,
      eventMicros: event.timeStamp.inMicroseconds,
    );
    if (coordinator.isStaleTerminal(event.pointer, event.timeStamp)) return;
    _auditTouch(event, 'up');
    if (_blockedPointers.remove(event.pointer)) {
      _pointers.remove(event.pointer);
      return;
    }
    final wasNavigation = coordinator.fingerState == FingerState.navigating;
    _releaseMicros = event.timeStamp.inMicroseconds;
    try {
      final terminal = _routedSample(event, capture ?? _pencilCapture);
      coordinator.handleUp(
        completeStylusSamples == null
            ? terminal
            : terminal.copyWith(position: completeStylusSamples.last.position),
        completeStylusSamples: completeStylusSamples,
      );
    } finally {
      // Pointer ownership must end even if synchronous stroke processing fails.
      _pointers.remove(event.pointer);
      if (_pointers.isEmpty) _audit.end(_auditCanvas, cancelled: false);
      if (_pointers.isEmpty && !_navigationRotationTicker.isActive) {
        _gestureStartPages = null;
      }
      if (_pointers.isEmpty && _activePageId == null) _finishHandle();
      if (_pointers.isEmpty && (wasNavigation || _navigationPending)) {
        _navigationPending = false;
        _viewportChanged();
      }
    }
  }

  void _cancelPointer(PointerCancelEvent event) {
    _audit.inputBoundary(
      _auditCanvas,
      phase: 'cancel',
      device: sample(event).device.name,
      pointer: event.pointer,
      eventMicros: event.timeStamp.inMicroseconds,
    );
    if (coordinator.isStaleTerminal(event.pointer, event.timeStamp)) return;
    _auditTouch(event, 'cancel');
    if (_blockedPointers.remove(event.pointer)) {
      _pointers.remove(event.pointer);
      return;
    }
    try {
      // UIKit cancelled this contact, not later Pencil lifecycles that may
      // already be waiting behind it. Global interruption uses cancel().
      if (_pencilCapture?.pointer == event.pointer) {
        _discardPencilCapture(_pencilCapture);
        _pencilCapture = null;
      }
      coordinator.handleCancel(event.pointer, timeStamp: event.timeStamp);
    } finally {
      _pointers.remove(event.pointer);
      if (_pointers.isEmpty) {
        _audit.end(_auditCanvas, cancelled: true);
        _gestureStartPages = null;
        _finishHandle();
        if (_navigationPending) {
          _navigationPending = false;
          _viewportChanged();
        }
      }
    }
  }

  bool selectedHit(Offset point) =>
      _pageAcceptsInput(editor.pageIndex) &&
      (_handle != null ||
          editor.selectedHit(
            point - _pageOffset,
            tolerance: 8 / viewport.scale,
          ));

  void _finishHandle({InteractionCoordinator? coordinatorOverride}) {
    final restore = _restoreTool, device = _handleDevice;
    _handle = null;
    _handleBounds = null;
    _restoreTool = null;
    _handleDevice = null;
    if (restore == null) return;
    final owner = coordinatorOverride ?? coordinator;
    if (device == InputDevice.touch) {
      // selectFingerTool would cancel the second finger taking over navigation.
      // The coordinator's surrounding dispatch notifies listeners afterwards.
      if (owner.fingerTool == InputTool.move) owner.fingerTool = restore;
    }
  }

  VoidCallback _appearanceComplete(String pageId) =>
      () => _appearingPages.remove(pageId);

  final _paperBudget = PaperRasterBudget();
  final _inkRasters = InkRasterCache();
  Timer? _rasterSettleTimer;
  bool _rasterViewSettled = true;
  final _inkAdmission = <String, ({Rect region, double scale})>{};

  Rect? _inkPaintRegion(NotePage page, Rect view, Offset origin) {
    const densePageObjects = 256;
    const band = 128.0;
    if (page.objects.length < densePageObjects) {
      _inkAdmission.remove(page.id);
      return null;
    }
    // Align the admission region to document bands, so a few pixels of
    // scrolling do not invalidate the retained paper display list.
    final paper = Offset.zero & page.size;
    final local = view
        .shift(-origin)
        .inflate((96 / View.of(context).devicePixelRatio + 2) / viewport.scale)
        .intersect(paper);
    final previous = _inkAdmission[page.id];
    if (previous != null &&
        viewport.scale >= previous.scale * .8 &&
        viewport.scale <= previous.scale * 1.25 &&
        previous.region.left <= local.left &&
        previous.region.top <= local.top &&
        previous.region.right >= local.right &&
        previous.region.bottom >= local.bottom) {
      final region = previous.region.intersect(paper);
      return region == paper ? null : region;
    }
    final region = Rect.fromLTRB(
      (local.left / band).floor() * band,
      (local.top / band).floor() * band,
      (local.right / band).ceil() * band,
      (local.bottom / band).ceil() * band,
    ).intersect(paper);
    _inkAdmission[page.id] = (region: region, scale: viewport.scale);
    // Only admission metadata is retained here, never page images or models.
    if (_inkAdmission.length > 64) {
      _inkAdmission.remove(_inkAdmission.keys.first);
    }
    if (region.isEmpty) return Rect.zero;
    return region == paper ? null : region;
  }

  Widget _paperPaint(
    NotePage page,
    Rect view,
    Offset origin, {
    int maxRuns = 128,
  }) {
    const raster = bool.fromEnvironment('NOTE_WEB_PAPER_RASTER') && kIsWeb;
    final painter = NotePainter(
      page: page,
      media: widget.media,
      inkCache: _cache,
      inkViewport: raster ? null : _inkPaintRegion(page, view, origin),
      pdfPixels: _pdfPixelsFor(page),
      allowBackgroundPreview: true,
    );
    final key = ValueKey('${page.id}:${identityHashCode(widget.media)}');
    if (raster) {
      return StaticPaperPaint(
        key: key,
        painter: painter,
        budget: _paperBudget,
        pixelScale: viewport.scale * View.of(context).devicePixelRatio,
        rotation: viewport.rotation,
        canBuild: () =>
            _pointers.isEmpty &&
            !coordinator.isPencilDown &&
            !editor.hasTransaction,
      );
    }
    return RetainedPaperPaint(
      key: _paperKeys.putIfAbsent(
        page.id,
        GlobalKey<RetainedPaperPaintState>.new,
      ),
      painter: painter,
      maxRuns: maxRuns,
      rasterCache: kIsWeb ? null : _inkRasters,
      rasterViewport: kIsWeb ? null : view.shift(-origin),
      refineDuringMotion:
          !coordinator.isPencilDown &&
          (!editor.hasTransaction ||
              _handle != null ||
              coordinator.fingerState == FingerState.navigating),
      pixelScale: viewport.scale * View.of(context).devicePixelRatio,
      rotation: viewport.rotation,
      allowReplacementRaster:
          _pointers.isEmpty &&
          !coordinator.isPencilDown &&
          !editor.hasTransaction,
      canRasterize:
          _rasterViewSettled &&
          _pointers.isEmpty &&
          !coordinator.isPencilDown &&
          !editor.hasTransaction,
    );
  }

  Widget _paperWithScribbleFade(
    NotePage page,
    Rect view,
    Offset origin, {
    required int maxRuns,
  }) {
    final patch = _scribblePatches[page.id];
    final region = patch?.bounds.intersect(view.shift(-origin).inflate(2));
    return Stack(
      children: [
        RepaintBoundary(
          child: _paperPaint(page, view, origin, maxRuns: maxRuns),
        ),
        if (patch != null && region != null && !region.isEmpty)
          Positioned.fromRect(
            rect: region,
            child: IgnorePointer(
              child: FadeTransition(
                opacity: _scribbleOpacity,
                child: RepaintBoundary(
                  child: CustomPaint(
                    painter: ScribbleFadePaint(
                      patch: patch,
                      region: region,
                      canvasColor: _canvasColor,
                      paperShadow: _paperShadow,
                      beforePicture: _scribblePictures[page.id],
                      paper: NotePainter(
                        page: patch.before,
                        media: widget.media,
                        pdfPixels: _pdfPixelsFor(page),
                        allowBackgroundPreview: true,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  List<Widget> _pageWidgets() {
    final view = _documentViewport;
    final visible = _continuous
        ? _layout.visiblePages(view)
        : [editor.pageIndex];
    final moving = _pageReorderFrom.isNotEmpty || _departingPages.isNotEmpty;
    final indices = moving
        ? {...visible, ..._pageReorderFrom.keys}.toList()
        : visible;
    final contentPapers =
        indices
            .where((i) => editor.notebook.pages[i].objects.isNotEmpty)
            .length +
        _departingPages.values
            .where((entry) => entry.page.objects.isNotEmpty)
            .length;
    final maxRuns = math.max(
      1,
      _cache.batches.maxChunks ~/ math.max(1, contentPapers),
    );
    final progress = moving
        ? Curves.easeInOutCubic.transform(_pageReorderAnimation.value)
        : 1.0;
    Offset position(int index) {
      if (!_continuous) return Offset.zero;
      final target = _layout.offsetOf(index);
      final start = _pageReorderFrom[index];
      return start == null ? target : Offset.lerp(start, target, progress)!;
    }

    if (moving && indices.remove(editor.pageIndex)) {
      indices.add(editor.pageIndex);
    }
    final retainedPages = {
      for (final index in indices) editor.notebook.pages[index].id,
      ..._departingPages.keys,
    };
    // This canvas owns the cache. Content edits prune each page separately;
    // viewport updates only need global pruning when page membership changes.
    if (!setEquals(_retainedInkPages, retainedPages)) {
      _cache.retainPages(retainedPages);
      _retainedInkPages = retainedPages;
    }
    _paperKeys.removeWhere((_, key) => key.currentState == null);
    return [
      for (final entry in _departingPages.entries)
        Positioned(
          left: 0,
          top: 0,
          key: ValueKey('departing-page-${entry.key}'),
          child: IgnorePointer(
            child: ExcludeSemantics(
              child: Transform(
                transform: viewport.matrix,
                alignment: Alignment.topLeft,
                child: Transform.translate(
                  offset: entry.value.position,
                  child: Opacity(
                    key: ValueKey('departing-page-opacity-${entry.key}'),
                    opacity: entry.value.opacity * (1 - progress),
                    child: DecoratedBox(
                      decoration: const BoxDecoration(
                        boxShadow: [_paperShadow],
                      ),
                      child: RepaintBoundary(
                        child: _paperPaint(
                          entry.value.page,
                          view,
                          entry.value.position,
                          maxRuns: maxRuns,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      for (final index in indices)
        Positioned(
          key: ValueKey('page-view-${editor.notebook.pages[index].id}'),
          left: 0,
          top: 0,
          child: Transform(
            transform: viewport.matrix,
            alignment: Alignment.topLeft,
            child: Transform.translate(
              offset: position(index),
              child: Opacity(
                key: ValueKey(
                  'page-visibility-${editor.notebook.pages[index].id}',
                ),
                opacity: _pageOpacity(index),
                child: TweenAnimationBuilder<double>(
                  tween: Tween<double>(
                    begin:
                        _appearingPages[editor.notebook.pages[index].id]
                            ?.from ??
                        1,
                    end: 1,
                  ),
                  duration: const Duration(milliseconds: 220),
                  onEnd: _appearanceComplete(editor.notebook.pages[index].id),
                  builder: (context, opacity, child) {
                    final id = editor.notebook.pages[index].id;
                    if (_appearingPages[id] case final appearance?) {
                      _appearingPages[id] = (
                        from: appearance.from,
                        shown: opacity,
                      );
                    }
                    return Opacity(opacity: opacity, child: child);
                  },
                  child: DecoratedBox(
                    decoration: const BoxDecoration(boxShadow: [_paperShadow]),
                    child: _paperWithScribbleFade(
                      editor.notebook.pages[index],
                      view,
                      position(index),
                      maxRuns: maxRuns,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
    ];
  }

  void _accessibleTransform({
    double rotation = 0,
    double scale = 1,
    String? axis,
  }) {
    if (editor.hasTransaction || !_canTransformSelection) return;
    final frame = _currentFrame;
    final shape = _edgeResizeFrame;
    if (frame == null || (axis != null && shape == null)) return;
    editor.beginTransaction('变换对象');
    final text = _selectedText;
    if (axis != null && text != null) {
      final x = axis == 'scaleX';
      _resizeTextBox(
        text,
        x
            ? Offset(shape!.rect.width * (scale - 1), 0)
            : Offset(0, shape!.rect.height * (scale - 1)),
        x ? const Offset(1, 0) : const Offset(0, 1),
      );
      editor.commitTransaction();
      return;
    }
    final bounded = _boundedScale(scale, axis: axis);
    _transformHandle(
      rotation: rotation,
      scale: axis == null ? bounded : 1,
      scaleX: axis == 'scaleX' ? bounded : 1,
      scaleY: axis == 'scaleY' ? bounded : 1,
      axisRotation: shape?.angle ?? 0,
      pivot: frame.rect.center,
    );
    _retainFrame(
      axis == null
          ? frame.transformed(rotation: rotation, scale: bounded)
          : null,
    );
    editor.commitTransaction();
  }

  bool _consumeBrowserWheelZoom(Offset position, double delta) {
    if (!mounted || ModalRoute.isCurrentOf(context) == false) return false;
    final target = _wheelTargetKey.currentContext?.findRenderObject();
    if (target is! RenderBox || !target.attached) return false;
    final hits = HitTestResult();
    GestureBinding.instance.hitTestInView(
      hits,
      position,
      View.of(context).viewId,
    );
    if (!hits.path.any((entry) => entry.target == target)) return false;
    _zoomWheelAt(target.globalToLocal(position), delta);
    return true;
  }

  void _zoomWheelAt(Offset position, double delta) {
    _finishPageReorder();
    widget.beforeInput?.call();
    _stopViewAnimation();
    _stopNavigationRotation();
    if (coordinator.hasActiveTransaction ||
        coordinator.fingerState != FingerState.idle) {
      cancel();
    }
    viewport.zoomAt(position, viewport.scale * math.exp(-delta / 420));
  }

  Color get _canvasColor => Theme.of(context).brightness == Brightness.dark
      ? const Color(0xff252528)
      : const Color(0xffebe9e6);

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final size = Size(constraints.maxWidth, constraints.maxHeight);
      if (viewportSize != size) {
        final previousSize = viewportSize;
        viewportSize = size;
        _scheduleMedia(settle: true);
        if (previousSize.isEmpty ||
            widget.focusDocument != null ||
            _fitScheduled) {
          _scheduleFit();
        } else {
          _preserveViewportOnResize(previousSize, size);
        }
      }
      return Listener(
        key: const ValueKey('note-canvas'),
        behavior: HitTestBehavior.opaque,
        onPointerDown: _routeDown,
        onPointerPanZoomStart: _startTrackpad,
        onPointerPanZoomUpdate: _updateTrackpad,
        onPointerPanZoomEnd: _endTrackpad,
        onPointerMove: (event) {
          _trackWaiting(event);
          _routePointer(() {
            _auditTouch(event, 'move');
            if (!_blockedPointers.contains(event.pointer)) {
              coordinator.handleMove(_routedSample(event, _pencilCapture));
            }
          });
        },
        onPointerUp: (event) {
          _trackWaiting(event);
          _routePointer(() => _up(event));
        },
        onPointerCancel: (event) {
          _trackWaiting(event);
          _routePointer(() => _cancelPointer(event));
        },
        onPointerSignal: (event) {
          if (event is PointerScrollEvent) {
            // Windows touch/driver compatibility signals must not cancel the
            // contact sequence that still owns this document's viewport.
            if (_hasDirectInput ||
                (_canvases[editor] ?? {this}).any(
                  (canvas) => canvas._trackpadPointer != null,
                )) {
              return;
            }
            _finishPageReorder();
            _stopViewAnimation();
            _stopNavigationRotation();
            final keys = HardwareKeyboard.instance.logicalKeysPressed;
            final zoom =
                keys.contains(LogicalKeyboardKey.controlLeft) ||
                keys.contains(LogicalKeyboardKey.controlRight) ||
                keys.contains(LogicalKeyboardKey.metaLeft) ||
                keys.contains(LogicalKeyboardKey.metaRight);
            if (_continuous && !zoom) {
              widget.beforeInput?.call();
              viewport.pan(-event.scrollDelta);
              return;
            }
            _zoomWheelAt(event.localPosition, event.scrollDelta.dy);
          }
        },
        child: ClipRect(
          key: _wheelTargetKey,
          child: ColoredBox(
            color: widget.transparentBackdrop
                ? Colors.transparent
                : _canvasColor,
            child: AnimatedBuilder(
              animation: Listenable.merge([
                viewport,
                editor,
                _rotationAnimation,
                _pageReorderAnimation,
              ]),
              builder: (context, _) => Semantics(
                customSemanticsActions: !_canTransformSelection
                    ? null
                    : {
                        const CustomSemanticsAction(
                          label: '选中内容顺时针旋转15度',
                        ): () =>
                            _accessibleTransform(rotation: math.pi / 12),
                        const CustomSemanticsAction(
                          label: '选中内容逆时针旋转15度',
                        ): () =>
                            _accessibleTransform(rotation: -math.pi / 12),
                        const CustomSemanticsAction(label: '放大选中内容'): () =>
                            _accessibleTransform(scale: 1.1),
                        const CustomSemanticsAction(label: '缩小选中内容'): () =>
                            _accessibleTransform(scale: 1 / 1.1),
                        if (_edgeResizeFrame != null) ...{
                          CustomSemanticsAction(
                            label: _selectedText != null ? '加宽文本框' : '加宽形状',
                          ): () =>
                              _accessibleTransform(scale: 1.1, axis: 'scaleX'),
                          CustomSemanticsAction(
                            label: _selectedText != null ? '收窄文本框' : '收窄形状',
                          ): () => _accessibleTransform(
                            scale: 1 / 1.1,
                            axis: 'scaleX',
                          ),
                          CustomSemanticsAction(
                            label: _selectedText != null ? '增高文本框' : '增高形状',
                          ): () =>
                              _accessibleTransform(scale: 1.1, axis: 'scaleY'),
                          CustomSemanticsAction(
                            label: _selectedText != null ? '降低文本框' : '降低形状',
                          ): () => _accessibleTransform(
                            scale: 1 / 1.1,
                            axis: 'scaleY',
                          ),
                        },
                      },
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    ..._pageWidgets(),
                    if (widget.searchHit case final hit?
                        when hit.pageId == editor.page.id)
                      Positioned.fill(
                        child: IgnorePointer(
                          child: FadeTransition(
                            opacity: widget.controlOpacity,
                            child: CustomPaint(
                              key: const ValueKey('search-highlight'),
                              painter: SearchHighlightPainter(
                                hit: hit,
                                toScreen: pageToScreen,
                              ),
                            ),
                          ),
                        ),
                      ),
                    Positioned.fill(
                      child: IgnorePointer(
                        child: RepaintBoundary(
                          child: LivePaintLayer(
                            canSeparate: _canPresentInkSeparately,
                            hasContent: () =>
                                _preview.points.isNotEmpty ||
                                _preview.shape != null ||
                                _waitingInk.strokes.any((s) => s.visible) ||
                                _currentFrame != null,
                            painter: _OverlayPainter(
                              preview: _preview,
                              waiting: _waitingInk,
                              controlOpacity: widget.controlOpacity,
                              viewport: viewport,
                              pageSize: editor.page.size,
                              background: editor.page.background,
                              pageOffset: _pageOffset,
                              pageLayout: _continuous ? _layout : null,
                              allowedPageIds: _rotationPages,
                              accent: const Color(0xff6e56cf),
                              handleFill: Color(
                                paperDisplayColor(editor.page.background),
                              ),
                              selection: _pageAcceptsInput(editor.pageIndex)
                                  ? _currentFrame
                                  : null,
                              eraserRadius: _effectiveEraserRadius,
                              edgeResizeFrame: _edgeResizeFrame,
                              locked: !_canTransformSelection,
                            ),
                          ),
                        ),
                      ),
                    ),
                    Positioned.fill(
                      child: FadeTransition(
                        opacity: widget.controlOpacity,
                        child: LassoMagnifier(
                          position: _lassoMagnifierPosition,
                          obstacles: widget.magnifierObstacles,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

class _Preview extends ChangeNotifier {
  double? _eraserRadius;
  double? get eraserRadius => _eraserRadius;
  set eraserRadius(double? value) {
    if (_eraserRadius == value) return;
    _eraserRadius = value;
    notifyListeners();
  }

  NoteObject? shape;
  void setShape(NoteObject? value) {
    if (shape == value) return;
    shape = value;
    notifyListeners();
  }

  final points = <InkPoint>[];
  final _observed = <InkPoint>[];
  InkOutlineBuilder? _observedOutline;
  InkGrainBuilder? _observedGrain;
  ContinuousInkPreview? _observedFragments;
  int _observedRenderedCount = 0, _observedFragmentCount = 0;
  int get visibleSampleCount => points.length + _observed.length;
  Path _path = Path();
  InkOutlineBuilder? _inkOutline;
  int _renderedSampleCount = 0;
  int get renderedSampleCount => _renderedSampleCount + _observedRenderedCount;

  void _prepareInkGeometry() {
    if (tool != InputTool.pen || _renderedSampleCount == points.length) return;
    final outline = _inkOutline ??= InkOutlineBuilder(brush);
    final grain = _inkGrain ??= InkGrainBuilder(brush);
    // Input only appends raw samples. Derive each newly arrived point once at
    // paint time, after the event burst has drained; never decimate storage or
    // repeat earlier spline construction to make a frame look smooth.
    while (_renderedSampleCount < points.length) {
      final point = points[_renderedSampleCount++];
      outline.add(point);
      grain.add(point);
    }
  }

  InkOutlineBuilder? get outline {
    _prepareInkGeometry();
    _prepareObservedGeometry();
    return _observedOutline ?? _inkOutline;
  }

  Path get path {
    return tool == InputTool.pen ? (outline?.path ?? _path) : _path;
  }

  Rect? _bounds, _observedBounds;
  Rect? get bounds => _observedBounds == null
      ? _bounds
      : _bounds?.expandToInclude(_observedBounds!) ?? _observedBounds;
  int _revision = 0, _fragmentRevision = -1;
  ContinuousPageLayout? _fragmentLayout;
  Offset? _fragmentOffset;
  ContinuousInkPreview? _fragmentPreview;
  int _fragmentSampleCount = 0;
  InkGrainBuilder? _inkGrain;
  InputTool tool = InputTool.pen;
  BrushPreset brush = const BrushPreset();
  int nativeCount = 0;
  void syncNative(List<InkPoint> documentPoints, Offset origin) {
    if (documentPoints.length <= nativeCount) return;
    final latestTime = documentPoints.last.time;
    final remaining = [
      for (final point in nativeCount == 0 ? points : _observed)
        if (point.time > latestTime) point,
    ];
    if (nativeCount == 0) clear();
    // Borrowed prefixes expire before authoritative geometry changes. Only
    // observations newer than the received hardware time remain provisional.
    _resetObservedGeometry();
    _observed.clear();
    _observedBounds = null;
    for (; nativeCount < documentPoints.length; nativeCount++) {
      add(documentPoints[nativeCount].translated(-origin), notify: false);
    }
    for (final point in remaining) {
      addObserved(point, notify: false);
    }
    notifyListeners();
  }

  void addObserved(InkPoint point, {bool notify = true}) {
    if (nativeCount == 0) {
      add(point, notify: notify);
      return;
    }
    if (point.time <= points.last.time) return;
    _observed.add(point);
    final pointBounds = Rect.fromPoints(point.offset, point.offset);
    _observedBounds =
        _observedBounds?.expandToInclude(pointBounds) ?? pointBounds;
    if (notify) notifyListeners();
  }

  void _prepareObservedGeometry() {
    if (_observed.isEmpty || tool != InputTool.pen) return;
    final outline = _observedOutline ??= _inkOutline!.previewContinuation();
    final grain = _observedGrain ??= _inkGrain!.previewContinuation();
    while (_observedRenderedCount < _observed.length) {
      final point = _observed[_observedRenderedCount++];
      outline.add(point);
      grain.add(point);
    }
  }

  void _resetObservedGeometry() {
    _observedOutline = null;
    _observedGrain = null;
    _observedFragments = null;
    _observedRenderedCount = _observedFragmentCount = 0;
  }

  void add(InkPoint point, {bool notify = true}) {
    final previous = points.lastOrNull;
    if (tool != InputTool.pen &&
        previous != null &&
        (previous.offset - point.offset).distance < 0.12 &&
        (previous.pressure - point.pressure).abs() < 0.03 &&
        (previous.tilt - point.tilt).abs() < 0.03 &&
        (previous.orientation - point.orientation).abs() < 0.03) {
      return;
    }
    if (tool != InputTool.pen) {
      if (points.isEmpty) {
        _path.moveTo(point.x, point.y);
      } else {
        _path.lineTo(point.x, point.y);
      }
    }
    points.add(point);
    final pointBounds = Rect.fromPoints(point.offset, point.offset);
    _bounds = _bounds?.expandToInclude(pointBounds) ?? pointBounds;
    _revision++;
    if (notify) notifyListeners();
  }

  Map<int, List<ContinuousInkFragment>> pageOutlines(
    ContinuousPageLayout layout,
    Offset pageOffset,
  ) {
    if (_fragmentPreview == null ||
        !identical(_fragmentLayout, layout) ||
        _fragmentOffset != pageOffset) {
      _fragmentPreview = ContinuousInkPreview(layout, brush);
      _fragmentSampleCount = 0;
      _fragmentRevision = -1;
      _fragmentLayout = layout;
      _fragmentOffset = pageOffset;
      _observedFragments = null;
      _observedFragmentCount = 0;
    }
    if (_fragmentRevision != _revision) {
      _observedFragments = null;
      _observedFragmentCount = 0;
      while (_fragmentSampleCount < points.length) {
        _fragmentPreview!.add(
          points[_fragmentSampleCount++].translated(pageOffset),
        );
      }
      _fragmentRevision = _revision;
    }
    if (_observed.isEmpty) return _fragmentPreview!.fragments;
    final continuation = _observedFragments ??= _fragmentPreview!
        .previewContinuation();
    while (_observedFragmentCount < _observed.length) {
      continuation.add(
        _observed[_observedFragmentCount++].translated(pageOffset),
      );
    }
    return continuation.fragments;
  }

  List<(Offset, double)> get grain {
    _prepareInkGeometry();
    _prepareObservedGeometry();
    return (_observedGrain ?? _inkGrain)?.dots ?? const [];
  }

  void clear() {
    nativeCount = 0;
    shape = null;
    points.clear();
    _observed.clear();
    _resetObservedGeometry();
    _path = Path();
    _inkOutline = null;
    _renderedSampleCount = 0;
    _bounds = _observedBounds = null;
    _revision++;
    _fragmentPreview = null;
    _fragmentSampleCount = 0;
    _fragmentRevision = -1;
    _fragmentLayout = null;
    _inkGrain = null;
    notifyListeners();
  }
}

class _OverlayPainter extends CustomPainter {
  _OverlayPainter({
    required this.preview,
    required this.waiting,
    required this.controlOpacity,
    required this.viewport,
    required this.pageSize,
    required this.background,
    required this.pageOffset,
    required this.pageLayout,
    required this.allowedPageIds,
    required this.accent,
    required this.handleFill,
    required this.selection,
    this.edgeResizeFrame,
    required this.locked,
    required this.eraserRadius,
    // The canvas AnimatedBuilder already rebuilds this delegate for viewport
    // changes. A second repaint subscription also invalidates an empty overlay.
  }) : super(repaint: Listenable.merge([preview, waiting, controlOpacity]));
  final Animation<double> controlOpacity;
  final _Preview preview;
  final _WaitingInk waiting;
  final ViewportController viewport;
  final Size pageSize;
  final PageBackground background;
  final Offset pageOffset;
  final ContinuousPageLayout? pageLayout;
  final Set<String>? allowedPageIds;
  final Color accent;
  final Color handleFill;
  final SelectionFrame? selection;
  final SelectionFrame? edgeResizeFrame;
  final bool locked;
  final double eraserRadius;
  bool _paintedContent = false;
  bool get _hasContent =>
      preview.points.isNotEmpty ||
      preview.shape != null ||
      waiting.strokes.any((stroke) => stroke.visible) ||
      selection != null;

  @override
  void paint(Canvas canvas, Size size) {
    _paintedContent = _hasContent;
    if (!_paintedContent) return;
    canvas.save();
    canvas.transform(viewport.matrix.storage);
    canvas.translate(pageOffset.dx, pageOffset.dy);
    if (preview.shape case final rawShape?) {
      final shape = paperAppearanceObject(rawShape, background);
      canvas.save();
      canvas.clipRect(Offset.zero & pageSize);
      applyObjectTransform(canvas, shape);
      canvas.drawPath(
        shapePath(shape),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..strokeWidth = shape.strokeWidth
          ..color = Color(shape.color).withValues(alpha: shape.opacity),
      );
      canvas.restore();
    } else if (preview.tool == InputTool.pen) {
      _paintInk(canvas, preview, pageOffset, pageSize);
    } else if (preview.tool == InputTool.lasso) {
      canvas.drawPath(
        preview.path,
        Paint()
          ..color = accent
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5 / viewport.scale,
      );
    } else if (preview.tool == InputTool.eraser && preview.points.isNotEmpty) {
      paintEraserCursor(
        canvas,
        center: preview.points.last.offset,
        radius: preview.eraserRadius ?? eraserRadius,
        scale: viewport.scale,
      );
    }
    for (final stroke in waiting.strokes) {
      if (!stroke.visible) continue;
      canvas.save();
      canvas.translate(
        stroke.origin.dx - pageOffset.dx,
        stroke.origin.dy - pageOffset.dy,
      );
      _paintInk(canvas, stroke.preview, stroke.origin, stroke.pageSize);
      canvas.restore();
    }
    if (selection case final frame? when controlOpacity.value > 0) {
      final paint = Paint()
        ..color = (locked ? Colors.grey : accent).withValues(
          alpha: controlOpacity.value,
        )
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1 / viewport.scale;
      final corners = frame.corners;
      canvas.drawPath(Path()..addPolygon(corners, true), paint);
      if (!locked) {
        for (final point in [...corners, ...?edgeResizeFrame?.edgeCenters]) {
          canvas.drawCircle(
            point,
            5 / viewport.scale,
            Paint()..color = handleFill.withValues(alpha: controlOpacity.value),
          );
          canvas.drawCircle(point, 5 / viewport.scale, paint);
        }
      }
    }
    canvas.restore();
  }

  void _paintInk(
    Canvas canvas,
    _Preview preview,
    Offset pageOffset,
    Size pageSize,
  ) {
    canvas.save();
    final layout = pageLayout;
    final sourceIndex = layout?.pageAt(pageOffset + const Offset(.1, .1));
    final paper = sourceIndex == null
        ? background
        : layout!.pages[sourceIndex].background;
    BrushPreset displayBrush(PageBackground background) =>
        paperAppearanceBrush(preview.brush, background);
    var brush = displayBrush(paper);
    final opacity =
        (preview.brush.opacity *
                (preview.brush.kind == BrushKind.highlighter
                    ? 0.38
                    : preview.brush.kind == BrushKind.pencil
                    ? 0.76
                    : 1.0))
            .clamp(0.0, 1.0);
    final paint = Paint()
      ..isAntiAlias = true
      ..color = Color(brush.color).withValues(alpha: opacity);
    final grainPaint = Paint()
      ..isAntiAlias = true
      ..color = Color(brush.color).withValues(alpha: opacity * .2);
    final bounds = preview.bounds;
    if (layout != null &&
        bounds != null &&
        (bounds.left < 0 ||
            bounds.top < 0 ||
            bounds.right > pageSize.width ||
            bounds.bottom > pageSize.height)) {
      // A page boundary introduces interpolated samples. Preview the same
      // fragments that commit will store, so spline ends cannot jump on lift.
      for (final entry in preview.pageOutlines(layout, pageOffset).entries) {
        if (allowedPageIds != null &&
            !allowedPageIds!.contains(layout.pages[entry.key].id)) {
          continue;
        }
        final offset = layout.offsetOf(entry.key) - pageOffset;
        brush = displayBrush(layout.pages[entry.key].background);
        paint.color = Color(brush.color).withValues(alpha: opacity);
        grainPaint.color = Color(brush.color).withValues(alpha: opacity * .2);
        canvas.save();
        canvas.translate(offset.dx, offset.dy);
        canvas.clipRect(Offset.zero & layout.pages[entry.key].size);
        for (final fragment in entry.value) {
          canvas.save();
          if (usesInkTones(preview.brush)) {
            paintInkOutline(canvas, fragment.outline, brush);
          } else {
            canvas.drawPath(fragment.outline.path, paint);
          }
          for (final dot in fragment.grain.dots) {
            canvas.drawCircle(dot.$1, dot.$2, grainPaint);
          }
          canvas.restore();
        }
        canvas.restore();
      }
    } else {
      canvas.clipRect(Offset.zero & pageSize);
      if (usesInkTones(preview.brush) && preview.outline != null) {
        paintInkOutline(canvas, preview.outline!, brush);
      } else {
        canvas.drawPath(preview.path, paint);
      }
      for (final dot in preview.grain) {
        canvas.drawCircle(dot.$1, dot.$2, grainPaint);
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_OverlayPainter oldDelegate) =>
      _hasContent || oldDelegate._paintedContent;
}

class _WaitingStroke {
  _WaitingStroke(
    this.capture,
    this.origin,
    this.pageSize,
    this.view,
    BrushPreset brush,
    PointerSample down,
  ) : downTime = down.timeStamp {
    preview.brush = brush;
    append(down);
  }
  final _PencilCapture capture;
  final Offset origin;
  final Size pageSize;
  final ViewportSnapshot view;
  final Duration downTime;
  final preview = _Preview();
  PointerSample? last;
  bool visible = true;
  void append(PointerSample point) {
    if (last != null && !point.isAfterOrDistinctFrom(last!)) return;
    last = point;
    final p = view.screenToDocument(point.position) - origin;
    preview.addObserved(
      InkPoint(
        p.dx,
        p.dy,
        time: point.timeStamp.inMicroseconds / 1000,
        pressure: point.pressure,
        tilt: point.tilt,
        orientation: point.orientation - view.rotation,
      ),
    );
  }
}

class _WaitingInk extends ChangeNotifier {
  final strokes = <_WaitingStroke>[];
  void add(_WaitingStroke stroke) {
    strokes.add(stroke);
    notifyListeners();
  }

  void remove(_WaitingStroke stroke) {
    strokes.remove(stroke);
    stroke.preview.dispose();
    notifyListeners();
  }

  void hide(_WaitingStroke stroke) {
    stroke.visible = false;
    notifyListeners();
  }

  void repaint() => notifyListeners();
  void clear() {
    if (strokes.isEmpty) return;
    for (final stroke in strokes) {
      stroke.preview.dispose();
    }
    strokes.clear();
    notifyListeners();
  }
}

class _PencilCapture {
  _PencilCapture({
    required this.pointer,
    required this.toCurrentScreen,
    required this.toDocument,
    required this.rotation,
    required this.view,
  });
  final Offset Function(Offset) toDocument;
  final double rotation;
  final ViewportSnapshot view;
  bool freezeFlutter = false;
  final live = <InkPoint>[];
  bool liveUnavailable = false, readingPreview = false, needsPreview = false;
  final int pointer;
  final Offset Function(Offset) toCurrentScreen;
  late final Future<PencilStrokeClaim?> claim;
  Future<PencilStrokeHistory?>? history;
  Object? error;
  bool discarded = false;
}
