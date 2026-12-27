import 'dart:async';
import 'dart:ui' as ui;
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../platform/browser_note_drag.dart';
import '../platform/native_drag_source.dart';
import '../core/text_fonts.dart';

Offset libraryNoteDragAnchor(Offset pointer, Rect previewRect, Size size) =>
    Offset(
      ((pointer.dx - previewRect.left) / previewRect.width).clamp(0, 1) *
          size.width,
      ((pointer.dy - previewRect.top) / previewRect.height).clamp(0, 1) *
          size.height,
    );
Rect? _rect(GlobalKey key) {
  final box = key.currentContext?.findRenderObject();
  return box is RenderBox && box.attached && box.hasSize
      ? box.localToGlobal(Offset.zero) & box.size
      : null;
}

bool _hit(GlobalKey key, Offset point) {
  final context = key.currentContext;
  final object = context?.findRenderObject();
  if (context == null ||
      object == null ||
      _rect(key)?.contains(point) != true) {
    return false;
  }
  final result = HitTestResult();
  GestureBinding.instance.hitTestInView(result, point, View.of(context).viewId);
  return result.path.any((entry) => identical(entry.target, object)) &&
      !result.path.any((entry) => entry.target is _DragBlockerRenderBox);
}

class LibraryDragBlocker extends SingleChildRenderObjectWidget {
  const LibraryDragBlocker({super.key, required super.child});
  @override
  RenderObject createRenderObject(BuildContext context) =>
      _DragBlockerRenderBox();
}

class _DragBlockerRenderBox extends RenderProxyBox {}

/// Signals readiness from the actual paper/icon paint, including the first
/// nonzero-opacity AnimatedSwitcher frame and newly visible sliver children.
class LibraryDragPreviewBoundary extends SingleChildRenderObjectWidget {
  const LibraryDragPreviewBoundary({
    super.key,
    required this.onPaintReady,
    required super.child,
  });
  final VoidCallback? onPaintReady;
  @override
  RenderObject createRenderObject(BuildContext context) =>
      _PreviewBoundary(onPaintReady);
  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderRepaintBoundary renderObject,
  ) {
    (renderObject as _PreviewBoundary).onPaintReady = onPaintReady;
  }
}

class _PreviewBoundary extends RenderRepaintBoundary {
  _PreviewBoundary(this.onPaintReady);
  VoidCallback? onPaintReady;
  bool get isPaintReady => layer is OffsetLayer && !debugNeedsPaint;
  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    onPaintReady?.call();
  }
}

class LibraryNoteDragCoordinator {
  LibraryNoteDragCoordinator({
    required this.enabled,
    required this.onStart,
    required this.onEnd,
    required this.onHover,
    this.onTouchHoldChanged,
    this.pointTarget,
  }) {
    bridge = BrowserNoteDragImplementation(
      sourceAt: (point) {
        if (!enabled()) return null;
        for (final source in sources.toList()) {
          if (source.widget.localOnly || !source._canStart(point)) {
            continue;
          }
          final rect = _rect(source._previewKey) ?? _rect(source._sourceKey);
          if (rect == null) continue;
          final snapshotReady = source._snapshot != null;
          if (!snapshotReady && source.widget.file == null) continue;
          return BrowserNoteDragSource(
            source.widget.id,
            source.dragAnchor(point, rect),
            () {
              _startNative(source);
              final pointer = source._pointer;
              if (pointer != null) {
                GestureBinding.instance.cancelPointer(pointer);
              }
            },
            imageKey: snapshotReady ? source._imageKey : null,
            file: source.widget.file,
          );
        }
        return null;
      },
      targetAt: _targetAt,
      onEnd: _endNative,
    );
  }

  void _startNative(_LibraryNoteDragSourceState source, [String? id]) {
    if (_disposed || nativeActive) return;
    nativeActive = true;
    _nativeId = id ?? source.widget.id;
    source._handedOff = true;
    if (!source._flutterActive) onStart(_nativeId!);
  }

  void _endNative() {
    if (!nativeActive) return;
    nativeActive = false;
    _nativeId = null;
    onHover(null);
    onEnd();
  }

  bool _targetAt(String id, Offset? point, bool commit) {
    if (!_disposed &&
        enabled() &&
        point != null &&
        nativeActive &&
        _nativeId == id) {
      final pointTarget = this.pointTarget;
      if (pointTarget != null) return pointTarget(id, point, commit);
      for (final target in targets.toList()) {
        if (_hit(target._key, point) && target.widget.canDrop(id)) {
          onHover(target.token);
          if (commit) target.widget.onDrop(id);
          return true;
        }
      }
    }
    onHover(null);
    return false;
  }

  final bool Function() enabled;
  final ValueChanged<String> onStart;
  final VoidCallback onEnd;
  final ValueChanged<Object?> onHover;
  final VoidCallback? onTouchHoldChanged;
  final _touchHolds = <int>{};
  bool get touchHeld => _touchHolds.isNotEmpty;

  void _touchHold(int pointer, bool held) {
    if (_disposed) return;
    final before = touchHeld;
    if (held) {
      _touchHolds.add(pointer);
    } else {
      _touchHolds.remove(pointer);
    }
    if (before != touchHeld) onTouchHoldChanged?.call();
  }

  /// Paper targets need the pointer position as well as the source identity.
  /// Flutter callers use a DragTarget; this is the native/browser counterpart.
  final bool Function(String id, Offset point, bool commit)? pointTarget;
  bool? _flutterPointAccepted;

  Offset? flutterPointerFor(String id, Offset feedbackOrigin) {
    for (final source in sources) {
      if (source._flutterActive && source.widget.id == id) {
        return feedbackOrigin + source._hotspot;
      }
    }
    return null;
  }

  bool acceptFlutterPoint(String id, Offset feedbackOrigin) {
    final point = flutterPointerFor(id, feedbackOrigin);
    return _flutterPointAccepted =
        point != null && pointTarget?.call(id, point, true) == true;
  }

  late final BrowserNoteDragImplementation bridge;
  final sources = <_LibraryNoteDragSourceState>{};
  final targets = <_LibraryNativeDropTargetState>{};
  String? _nativeId;
  bool _disposed = false;
  bool nativeActive = false;
  void cancel() => bridge.cancel();
  void dispose() {
    _disposed = true;
    _touchHolds.clear();
    bridge.dispose();
    _endNative();
  }
}

class LibraryNativeDropTarget extends StatefulWidget {
  const LibraryNativeDropTarget({
    super.key,
    required this.coordinator,
    required this.canDrop,
    required this.onDrop,
    required this.builder,
  });
  final LibraryNoteDragCoordinator coordinator;
  final bool Function(String) canDrop;
  final ValueChanged<String> onDrop;
  final Widget Function(Object token) builder;
  @override
  State<LibraryNativeDropTarget> createState() =>
      _LibraryNativeDropTargetState();
}

class _LibraryNativeDropTargetState extends State<LibraryNativeDropTarget> {
  final _key = GlobalKey();
  final token = Object();
  @override
  void initState() {
    super.initState();
    widget.coordinator.targets.add(this);
  }

  @override
  void dispose() {
    widget.coordinator.targets.remove(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      Listener(key: _key, child: widget.builder(token));
}

class LibraryNoteDragSource extends StatefulWidget {
  const LibraryNoteDragSource({
    super.key,
    required this.id,
    required this.enabled,
    required this.coordinator,
    required this.aspectRatio,
    required this.builder,
    required this.revision,
    this.file,
    this.prepareFiles,
    this.count = 1,
    this.iconOnly = false,
    this.keepPointerClear = false,
    this.liftAbovePointer = false,
    this.localOnly = false,
  });
  final String id;
  final Object revision;
  final DragFileOffer? file;
  final List<DragFileOffer> Function()? prepareFiles;
  final int count;
  final bool enabled, iconOnly, localOnly;

  /// Keep a paper target indicator visible below the lifted preview.
  final bool keepPointerClear;
  final bool liftAbovePointer;
  final double aspectRatio;
  final LibraryNoteDragCoordinator coordinator;
  final Widget Function(GlobalKey previewKey, VoidCallback paintReady) builder;
  @override
  State<LibraryNoteDragSource> createState() => _LibraryNoteDragSourceState();
}

class _LibraryNoteDragSourceState extends State<LibraryNoteDragSource> {
  final _previewKey = GlobalKey(), _sourceKey = GlobalKey();
  final _imageKey = Object();
  ui.Image? _snapshot;
  ({ui.Image? image, Size size})? _dragPreview;
  Uint8List? _nativePreview;
  int? _pointer;
  Offset _hotspot = Offset.zero;
  Offset dragAnchor(Offset pointer, Rect rect) => widget.liftAbovePointer
      ? Offset(previewSize.width / 2, previewSize.height + 36)
      : widget.keepPointerClear
      ? Offset(-16, previewSize.height + 16)
      : libraryNoteDragAnchor(pointer, rect, previewSize);
  double _liftProgress = .9;
  int _generation = 0;
  bool _scheduled = false, _capturing = false, _flutterActive = false;

  bool _handedOff = false;
  bool _canStart(Offset point) =>
      (widget.enabled || widget.file != null) &&
      widget.coordinator.enabled() &&
      _hit(_sourceKey, point);
  // A card may be temporarily reparented into a menu overlay. Measure its
  // icon after paint, never from an inactive GlobalKey during build.
  double _iconWidth = 24;
  Size get previewSize {
    final width = widget.iconOnly ? _iconWidth : 64.0;
    return Size(width, width / widget.aspectRatio);
  }

  @override
  void initState() {
    super.initState();
    widget.coordinator.sources.add(this);
  }

  @override
  void didUpdateWidget(LibraryNoteDragSource oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.revision, widget.revision)) {
      _generation++;
      _scheduled = false;
      _capturing = false;
      _snapshot?.dispose();
      _snapshot = null;
      _nativePreview = null;
      widget.coordinator.bridge.removeImage(_imageKey);
    }
  }

  void _ready() {
    if (_scheduled || _capturing || _snapshot != null) return;
    final revision = widget.revision;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (mounted && identical(revision, widget.revision)) {
        unawaited(_capture());
      }
    });
  }

  Future<void> _capture() async {
    final boundary = _previewKey.currentContext?.findRenderObject();
    if (boundary is! _PreviewBoundary ||
        !boundary.hasSize ||
        boundary.size.isEmpty) {
      return;
    }
    if (!boundary.isPaintReady) return;
    if (widget.iconOnly) _iconWidth = boundary.size.width.clamp(1.0, 64.0);
    final generation = ++_generation;
    _capturing = true;
    try {
      final captured = await boundary.toImage(
        pixelRatio: previewSize.width / boundary.size.width,
      );
      final ui.Image image;
      if (widget.iconOnly) {
        image = captured;
      } else {
        // All platforms receive the same rounded, transparent PNG. Reuse the
        // painted paper color instead of adding a platform-specific backing.
        try {
          final recorder = ui.PictureRecorder();
          final canvas = Canvas(recorder);
          canvas.clipRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(
                0,
                0,
                captured.width.toDouble(),
                captured.height.toDouble(),
              ),
              const Radius.circular(4),
            ),
          );
          canvas.drawImage(captured, Offset.zero, Paint());
          final picture = recorder.endRecording();
          try {
            image = picture.toImageSync(captured.width, captured.height);
          } finally {
            picture.dispose();
          }
        } finally {
          captured.dispose();
        }
      }
      if (!mounted || generation != _generation) {
        image.dispose();
        return;
      }
      final previous = _snapshot;
      setState(() => _snapshot = image);
      previous?.dispose();
      final encodingImage = image.clone();
      final ByteData? png;
      try {
        png = await encodingImage.toByteData(format: ui.ImageByteFormat.png);
      } finally {
        encodingImage.dispose();
      }
      if (mounted && generation == _generation && png != null) {
        final bytes = png.buffer.asUint8List();
        if (NativeDragRegistry.supported) _nativePreview = bytes;
        widget.coordinator.bridge.cacheImage(_imageKey, bytes, previewSize);
      }
    } finally {
      if (generation == _generation) _capturing = false;
    }
  }

  @override
  void dispose() {
    _generation++;
    widget.coordinator.sources.remove(this);
    if (_flutterActive && !_handedOff && !widget.coordinator.nativeActive) {
      if (_pointer != null) GestureBinding.instance.cancelPointer(_pointer!);
      widget.coordinator.onEnd();
    }
    widget.coordinator.bridge.removeImage(_imageKey);
    _snapshot?.dispose();
    _dragPreview?.image?.dispose();
    super.dispose();
  }

  void _returnPreview(Offset from) {
    final preview = _dragPreview;
    if (preview == null) return;
    final cover = _rect(_previewKey), source = cover ?? _rect(_sourceKey);
    if (source == null) return;
    final destination = preview.image != null && cover != null
        ? cover
        : Rect.fromCenter(
            center: source.center,
            width: preview.size.width,
            height: preview.size.height,
          );
    final image = preview.image?.clone();
    final overlay = Overlay.of(context);
    final overlayBox = overlay.context.findRenderObject()! as RenderBox;
    final origin = overlayBox.localToGlobal(Offset.zero);
    final progress = _liftProgress;
    // The lift scales around the grab point. Start the return at the exact
    // displayed size and position even if the user releases during the lift.
    final start = from - origin + _hotspot * (1 - progress);
    late final OverlayEntry entry;
    entry = OverlayEntry(
      builder: (_) => _ReturningPreview(
        image: image,
        from: start & (preview.size * progress),
        to: () {
          final live = mounted
              ? _rect(cover == null ? _sourceKey : _previewKey)
              : null;
          final rect = live == null
              ? destination
              : (preview.image != null && cover != null
                    ? live
                    : Rect.fromCenter(
                        center: live.center,
                        width: preview.size.width,
                        height: preview.size.height,
                      ));
          return rect.shift(-origin);
        },
        initialOpacity: progress,
        onEnd: () {
          entry.remove();
          entry.dispose();
        },
      ),
    );
    overlay.insert(entry);
  }

  @override
  Widget build(BuildContext context) {
    final coordinator = widget.coordinator;
    final sourceId = widget.id;
    return Listener(
      key: _sourceKey,
      onPointerDown: (event) {
        _pointer = event.pointer;
      },
      child: NativeDragSource(
        moveAfterHold: libraryItemLift,
        dragSlop: libraryItemDragSlop,
        filename: widget.file?.name,
        mimeType: widget.file?.mime,
        prepareFile: widget.file?.read,
        prepareFiles: widget.prepareFiles,
        count: widget.count,
        hitTest: (point) =>
            (!widget.localOnly ||
                    (widget.prepareFiles != null &&
                        NativeDragRegistry.supportsMultipleFiles)) &&
                _canStart(point)
            ? _rect(_sourceKey)
            : null,
        preview: (origin) {
          final bytes = _nativePreview, rect = _rect(_previewKey);
          if (bytes == null || rect == null) return null;
          final size = previewSize;
          return (bytes: bytes, size: size, hotspot: dragAnchor(origin, rect));
        },
        onStarted: (_) => coordinator._startNative(this, sourceId),
        onEnded: coordinator._endNative,
        localTarget: (_, point, commit) =>
            coordinator._targetAt(sourceId, point, commit),
        child: _LibraryNoteDraggable(
          onTouchHoldChanged: coordinator._touchHold,
          data: widget.id,
          maxSimultaneousDrags:
              (widget.enabled && (widget.localOnly || _snapshot != null)) ||
                  widget.file != null
              ? 1
              : 0,
          // Arming file export does not mean the OS has taken this gesture.
          // Keep touch moves local until a native drag actually starts.
          allowPointer: (event) =>
              !(event.kind == PointerDeviceKind.mouse &&
                  NativeDragRegistry.supported &&
                  widget.file != null) &&
              _canStart(event.position),
          dragAnchorStrategy: (_, _, point) => _hotspot = dragAnchor(
            point,
            _rect(_previewKey) ?? (point & previewSize),
          ),
          onDragStarted: () {
            // A cover may finish loading while the drag is still active.
            // Return the same visual that left the card, not the new cover.
            _dragPreview = (image: _snapshot?.clone(), size: previewSize);
            _liftProgress = .9;
            _flutterActive = true;
            _handedOff = widget.coordinator.nativeActive;
            widget.coordinator._flutterPointAccepted = null;
            if (!widget.coordinator.nativeActive) {
              widget.coordinator.onStart(widget.id);
            }
          },
          onDragEnd: (details) {
            _flutterActive = false;
            if (!mounted) return;
            if (!_handedOff && !widget.coordinator.nativeActive) {
              final accepted =
                  widget.coordinator._flutterPointAccepted ??
                  details.wasAccepted;
              widget.coordinator._flutterPointAccepted = null;
              if (!accepted) _returnPreview(details.offset);
              widget.coordinator.onEnd();
            }
            _dragPreview?.image?.dispose();
            _dragPreview = null;
          },
          feedback: _SnapshotFeedback(
            count: widget.count,
            image: _snapshot,
            size: previewSize,
            hotspot: () => _hotspot,
            onProgress: (value) => _liftProgress = value,
          ),
          child: widget.builder(_previewKey, _ready),
        ),
      ),
    );
  }
}

class _SnapshotFeedback extends StatefulWidget {
  const _SnapshotFeedback({
    required this.image,
    required this.count,
    required this.size,
    required this.hotspot,
    required this.onProgress,
  });
  final Offset Function() hotspot;
  final ui.Image? image;
  final int count;
  final Size size;
  final ValueChanged<double> onProgress;
  @override
  State<_SnapshotFeedback> createState() => _SnapshotFeedbackState();
}

class _SnapshotFeedbackState extends State<_SnapshotFeedback> {
  ui.Image? _image;
  @override
  void initState() {
    super.initState();
    _image = widget.image?.clone();
  }

  @override
  void dispose() {
    _image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(begin: .9, end: 1),
    duration: const Duration(milliseconds: 90),
    curve: Curves.easeOutCubic,
    builder: (_, value, child) {
      widget.onProgress(value);
      return Opacity(
        opacity: value,
        child: Transform.scale(
          scale: value,
          alignment: Alignment(
            widget.hotspot().dx / widget.size.width * 2 - 1,
            widget.hotspot().dy / widget.size.height * 2 - 1,
          ),
          child: child,
        ),
      );
    },
    child: SizedBox(
      key: const ValueKey('library-drag-preview'),
      width: widget.size.width,
      height: widget.size.height,
      child: Stack(
        clipBehavior: Clip.none,
        fit: StackFit.expand,
        children: [
          _DragPreviewFace(_image),
          if (widget.count > 1)
            Positioned(
              right: -8,
              top: -8,
              child: Container(
                key: const ValueKey('library-drag-count'),
                constraints: const BoxConstraints(minWidth: 20, minHeight: 20),
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 4),
                decoration: const BoxDecoration(
                  color: Color(0xff3b82f6),
                  borderRadius: BorderRadius.all(Radius.circular(10)),
                ),
                child: Text(
                  '${widget.count}',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontFamily: noteFontFamily('sans-serif'),
                    height: 1,
                    color: Colors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    decoration: TextDecoration.none,
                  ),
                ),
              ),
            ),
        ],
      ),
    ),
  );
}

class _DragPreviewFace extends StatelessWidget {
  const _DragPreviewFace(this.image);
  final ui.Image? image;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(4);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: const [
          BoxShadow(
            color: Color(0x40000000),
            blurRadius: 8,
            offset: Offset(0, 3),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: image != null
            ? RawImage(image: image, fit: BoxFit.fill)
            : const ColoredBox(
                color: Color(0xff343e50),
                child: Center(
                  child: Icon(LucideIcons.fileText, color: Colors.white),
                ),
              ),
      ),
    );
  }
}

class _LibraryNoteDraggable extends Draggable<String> {
  const _LibraryNoteDraggable({
    required super.data,
    required super.maxSimultaneousDrags,
    required super.feedback,
    required super.child,
    required super.dragAnchorStrategy,
    super.onDragStarted,
    super.onDragEnd,
    required this.allowPointer,
    required this.onTouchHoldChanged,
  });
  final bool Function(PointerDownEvent) allowPointer;
  final void Function(int pointer, bool held) onTouchHoldChanged;
  @override
  MultiDragGestureRecognizer createRecognizer(
    GestureMultiDragStartCallback onStart,
  ) =>
      _LibraryNoteDragRecognizer(allowPointer, onTouchHoldChanged)
        ..onStart = onStart;
}

class _LibraryNoteDragRecognizer extends ImmediateMultiDragGestureRecognizer {
  _LibraryNoteDragRecognizer(this.allowPointer, this.onTouchHoldChanged);
  final bool Function(PointerDownEvent) allowPointer;
  final void Function(int pointer, bool held) onTouchHoldChanged;

  @override
  bool isPointerAllowed(PointerDownEvent event) =>
      super.isPointerAllowed(event) && allowPointer(event);

  @override
  MultiDragPointerState createNewPointerState(PointerDownEvent event) {
    if (event.kind == PointerDeviceKind.touch) {
      return _LibraryTouchDrag(
        event.position,
        event.kind,
        gestureSettings,
        (held) => onTouchHoldChanged(event.pointer, held),
      );
    }
    return super.createNewPointerState(event);
  }
}

const libraryItemHold = Duration(milliseconds: 500);
const libraryItemLift = Duration(milliseconds: 225);
const libraryItemDragSlop = 12.0;

// Resolve on deliberate movement, not the timer: a stationary release
// must still reach the card's tap or context menu.
class _LibraryTouchDrag extends MultiDragPointerState {
  _LibraryTouchDrag(
    super.initialPosition,
    super.kind,
    super.gestureSettings,
    this.onHoldChanged,
  ) {
    _timer = Timer(libraryItemLift, () {
      _held = true;
      // Exclude a held source from the full-width drawer swipe before moving.
      // Taps and the stationary menu still participate in the gesture arena.
      onHoldChanged(true);
      _startIfMoved();
    });
  }

  final ValueChanged<bool> onHoldChanged;
  late final Timer _timer;
  bool _held = false;
  GestureMultiDragStartCallback? _starter;

  @override
  void accepted(GestureMultiDragStartCallback starter) {
    _starter = starter;
    _startIfMoved();
  }

  @override
  void checkForResolutionAfterMove() {
    if (_held) {
      if ((pendingDelta?.distance ?? 0) > libraryItemDragSlop) {
        resolve(GestureDisposition.accepted);
      }
      _startIfMoved();
    } else if (pendingDelta!.distance > libraryItemDragSlop) {
      _timer.cancel();
      resolve(GestureDisposition.rejected);
    }
  }

  void _startIfMoved() {
    final starter = _starter;
    if (!_held ||
        starter == null ||
        (pendingDelta?.distance ?? 0) <= libraryItemDragSlop) {
      return;
    }
    _starter = null;
    starter(initialPosition);
  }

  @override
  void dispose() {
    _timer.cancel();
    if (_held) onHoldChanged(false);
    super.dispose();
  }
}

class _ReturningPreview extends StatefulWidget {
  const _ReturningPreview({
    required this.image,
    required this.from,
    required this.to,
    required this.initialOpacity,
    required this.onEnd,
  });
  final ui.Image? image;
  final Rect from;
  final Rect Function() to;
  final double initialOpacity;
  final VoidCallback onEnd;
  @override
  State<_ReturningPreview> createState() => _ReturningPreviewState();
}

class _ReturningPreviewState extends State<_ReturningPreview> {
  @override
  void dispose() {
    widget.image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(begin: 0, end: 1),
    duration: const Duration(milliseconds: 120),
    curve: Curves.easeOutCubic,
    onEnd: widget.onEnd,
    builder: (_, value, child) => Positioned.fromRect(
      rect: Rect.lerp(widget.from, widget.to(), value)!,
      child: IgnorePointer(
        key: const ValueKey('library-drag-return-preview'),
        child: Opacity(
          opacity: widget.initialOpacity * (1 - value),
          child: child,
        ),
      ),
    ),
    child: _DragPreviewFace(widget.image),
  );
}
