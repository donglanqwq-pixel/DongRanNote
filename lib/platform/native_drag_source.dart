import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'browser_note_drag_types.dart';

typedef NativeDragFile = Future<Uint8List?> Function();
typedef LocalDragTarget = bool Function(Offset? point, bool commit);
typedef NativeDragPreview = ({Uint8List bytes, Size size, Offset hotspot});

class NativeDragRegistry {
  static bool get supportsMultipleFiles =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  static bool get supported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.windows);
  static const channel = MethodChannel('lightweight_notes/drop');
  static MethodChannel channelForView(int viewId) =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.windows && viewId != 0
      ? MethodChannel('lightweight_notes/drop/$viewId')
      : channel;
  static final _sources = <String, _NativeDragOffer>{};
  static final _retained = <String>{};
  static int _nextId = 0;

  static Future<Uint8List?> prepare(String id, [int? index]) async =>
      await _sources[id]?.prepare(index);

  static void started(String id) => _sources[id]?.started();

  static void ended(String id) => _sources[id]?.ended();

  static bool target(String id, Offset? point, bool commit) =>
      _sources[id]?.targetAt(point, commit) ?? false;

  static void retain(String id) {
    if (_sources.containsKey(id)) _retained.add(id);
  }

  static void release(String id) {
    _retained.remove(id);
    _sources.remove(id);
  }

  static void discardUnretained(String id) {
    if (!_retained.contains(id)) _sources.remove(id);
  }

  static void send(String method, Object arguments, {int viewId = 0}) {
    unawaited(
      channelForView(viewId)
          .invokeMethod<void>(method, arguments)
          .catchError((Object _) {}),
    );
  }
}

class _NativeDragOffer {
  _NativeDragOffer(
    this.readFile,
    this.start,
    this.end,
    this.target,
    this.files,
  );
  final NativeDragFile? readFile;
  final List<DragFileOffer> files;
  final _fileReads = <int, Future<Uint8List?>>{};
  final VoidCallback? start, end;
  final LocalDragTarget? target;
  Future<Uint8List?>? _reading;

  bool _started = false, _ended = false, _committed = false;
  void started() {
    if (_started || _ended) return;
    _started = true;
    start?.call();
  }

  void ended() {
    if (!_started || _ended) return;
    _ended = true;
    end?.call();
  }

  bool targetAt(Offset? point, bool commit) {
    if (_ended || _committed) return false;
    final accepted = target?.call(point, commit) ?? false;
    if (commit && accepted) _committed = true;
    return accepted;
  }

  Future<Uint8List?>? prepare(int? index) {
    if (files.isNotEmpty) {
      // A batch never falls back to the first file for an old receiver.
      if (index == null || index < 0 || index >= files.length) return null;
      return _fileReads[index] ??= Future<Uint8List?>.sync(files[index].read)
          .whenComplete(() {
            _fileReads.remove(index);
          });
    }
    final read = readFile;
    if (read == null) return null;
    // Pasteboards and item providers can request several representations of
    // the same drag at once. Share the read, without retaining a large payload
    // for the full lifetime of the system URI.
    return _reading ??= Future<Uint8List?>.sync(read)
        .whenComplete(() => _reading = null);
  }
}

/// Arms the system drag from the same source that accepts a tap and local move.
class NativeDragSource extends StatefulWidget {
  const NativeDragSource({
    super.key,
    required this.child,
    this.filename,
    this.mimeType,
    this.prepareFile,
    this.prepareFiles,
    this.count = 1,
    this.text,
    this.hitTest,
    this.onStarted,
    this.onEnded,
    this.localTarget,
    this.hold = Duration.zero,
    this.moveAfterHold = Duration.zero,
    this.preview,
    this.dragSlop = 8,
  });

  final Widget child;
  final String? filename, mimeType, text;
  final NativeDragFile? prepareFile;
  final List<DragFileOffer> Function()? prepareFiles;
  final int count;
  final Rect? Function(Offset point)? hitTest;
  final void Function(Offset point)? onStarted;
  final VoidCallback? onEnded;
  final bool Function(Offset origin, Offset? point, bool commit)? localTarget;
  final Duration hold;

  /// Touch sources that lift only after a hold followed by deliberate motion.
  /// Kept separate from [hold], which arms stationary object export.
  final Duration moveAfterHold;
  final NativeDragPreview? Function(Offset origin)? preview;
  final double dragSlop;

  @override
  State<NativeDragSource> createState() => _NativeDragSourceState();
}

class _NativeDragSourceState extends State<NativeDragSource> {
  String? _pressId;
  int? _pointer;
  Offset _origin = Offset.zero;
  Stopwatch? _clock;
  bool _sentBegin = false;
  int _pressViewId = 0;

  void _arm(PointerDownEvent event) {
    if (_pointer != null) {
      if (event.pointer != _pointer && widget.hold > Duration.zero) _disarm();
      return;
    }
    final windowsPen =
        defaultTargetPlatform == TargetPlatform.windows &&
        (event.kind == PointerDeviceKind.stylus ||
            event.kind == PointerDeviceKind.invertedStylus);
    if ((event.kind != PointerDeviceKind.touch &&
            event.kind != PointerDeviceKind.mouse &&
            !windowsPen) ||
        event.buttons != kPrimaryButton) {
      return;
    }
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    final view = View.of(context);
    final hit = widget.hitTest;
    final rect = hit == null
        ? box.localToGlobal(Offset.zero) & box.size
        : hit(event.position);
    if (rect == null || rect.isEmpty) return;
    final file = widget.prepareFile;
    final files = widget.prepareFiles?.call() ?? const <DragFileOffer>[];
    if (widget.prepareFiles != null && files.isEmpty) return;
    final id = (++NativeDragRegistry._nextId).toString();
    final origin = event.position;
    final start = widget.onStarted, target = widget.localTarget;
    final preview = widget.preview?.call(origin);
    NativeDragRegistry._sources[id] = _NativeDragOffer(
      file,
      () {
        start?.call(origin);
        GestureBinding.instance.cancelPointer(event.pointer);
      },
      widget.onEnded,
      target == null ? null : (point, commit) => target(origin, point, commit),
      List<DragFileOffer>.unmodifiable(files),
    );
    _pressId = id;
    _pointer = event.pointer;
    _origin = origin;
    _clock = Stopwatch()..start();
    _sentBegin = false;
    _pressViewId = view.viewId;
    NativeDragRegistry.send('armDrag', {
      'id': id,
      'text': widget.text,
      'name': widget.filename,
      'mimeType': widget.mimeType,
      'count': widget.count,
      if (files.isNotEmpty)
        'files': [
          for (final file in files) {'name': file.name, 'mimeType': file.mime},
        ],
      'local': target != null,
      'holdMs': widget.hold.inMilliseconds,
      'moveAfterHoldMs': widget.moveAfterHold.inMilliseconds,
      'dragSlop': widget.dragSlop,
      'mouse': event.kind == PointerDeviceKind.mouse,
      'x': rect.left,
      'y': rect.top,
      'width': rect.width,
      'height': rect.height,
      'gripX': origin.dx,
      'gripY': origin.dy,
      'viewWidth': view.physicalSize.width / view.devicePixelRatio,
      'viewHeight': view.physicalSize.height / view.devicePixelRatio,
      if (preview != null) ...{
        'preview': preview.bytes,
        'previewWidth': preview.size.width,
        'previewHeight': preview.size.height,
        'hotspotX': preview.hotspot.dx,
        'hotspotY': preview.hotspot.dy,
      },
    }, viewId: _pressViewId);
  }

  void _disarm() {
    if (_pointer == null) return;
    _pointer = null;
    _clock = null;
    final id = _pressId!;
    _pressId = null;
    NativeDragRegistry.send('disarmDrag', id, viewId: _pressViewId);
  }

  @override
  void dispose() {
    _disarm();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!NativeDragRegistry.supported) return widget.child;
    final enabled = widget.prepareFiles != null
        ? NativeDragRegistry.supportsMultipleFiles
        : widget.prepareFile != null || widget.text != null;
    // A lifted menu still owns the card's live thumbnail. Switching to
    // selection must not remount its anchor when the drag offer changes.
    return Listener(
      behavior: enabled ? HitTestBehavior.opaque : HitTestBehavior.deferToChild,
      onPointerDown: enabled ? _arm : null,
      onPointerMove: (event) {
        if (event.pointer != _pointer ||
            (event.position - _origin).distance <= widget.dragSlop) {
          return;
        }
        if ((_clock?.elapsed ?? Duration.zero) < widget.hold) {
          _disarm();
        } else if ((defaultTargetPlatform == TargetPlatform.android ||
                defaultTargetPlatform == TargetPlatform.windows) &&
            !_sentBegin &&
            (widget.hold == Duration.zero ||
                defaultTargetPlatform == TargetPlatform.windows)) {
          final delay =
              event.kind == PointerDeviceKind.touch &&
                  widget.hold == Duration.zero
              ? const Duration(milliseconds: 225)
              : Duration.zero;
          if (_clock!.elapsed >= delay) {
            _sentBegin = true;
            NativeDragRegistry.send(
              'beginArmDrag',
              _pressId!,
              viewId: _pressViewId,
            );
          } else {
            // An ordinary swipe must stay a scroll, even if the finger pauses.
            _disarm();
          }
        }
      },
      onPointerUp: (event) {
        if (event.pointer == _pointer) _disarm();
      },
      onPointerCancel: (event) {
        if (event.pointer == _pointer) _disarm();
      },
      child: widget.child,
    );
  }
}
