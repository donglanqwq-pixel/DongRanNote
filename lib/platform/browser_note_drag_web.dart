import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:web/web.dart' as web;

import 'browser_note_drag_types.dart';

bool get browserLocalDragActive => _activeLocalDrags > 0;
int _activeLocalDrags = 0;
const _originMime = 'application/x-dongrannote-drag-origin';
final _dragOrigin = List.generate(
  4,
  (_) => math.Random.secure().nextInt(1 << 30),
).join('-');
bool isCurrentWindowDrag(web.DataTransfer transfer) =>
    transfer.getData(_originMime) == _dragOrigin;

extension type _ClientPoint(JSObject object) implements JSObject {
  external JSNumber get clientX;
  external JSNumber get clientY;
}

@JS('PointerEvent')
extension type _CopiedPointerEvent._(JSObject object)
    implements web.PointerEvent {
  external factory _CopiedPointerEvent(String type, web.PointerEvent init);
}

Offset _point(JSObject event) {
  final point = _ClientPoint(event);
  return Offset(point.clientX.toDartDouble, point.clientY.toDartDouble);
}

class BrowserNoteDragImplementation {
  BrowserNoteDragImplementation({
    required this.sourceAt,
    required this.targetAt,
    required this.onEnd,
  }) {
    _listen(
      'pointermove',
      ((web.PointerEvent e) {
        if (e.pointerType != 'mouse' || !e.isPrimary || _active != null) return;
        final point = _point(e);
        if (_pending case final source?) {
          if (source.hold > Duration.zero &&
              (_pressClock?.elapsed ?? Duration.zero) < source.hold &&
              (point - _pressPoint).distance > _holdSlop) {
            // Flutter receives the original move and keeps the ordinary edit.
            _finish();
          }
        } else if (e.buttons == 0) {
          _warm(sourceAt(point)?.file);
        }
      }).toJS,
    );
    _listen(
      'pointerdown',
      ((web.PointerEvent e) {
        if (_replayingPointerDown) return;
        _finish();
        if (e.pointerType != 'mouse' || !e.isPrimary || e.button != 0) {
          return;
        }
        final source = sourceAt(_point(e));
        if (source == null ||
            (source.imageKey != null &&
                _images[source.imageKey]?.complete != true &&
                source.file == null)) {
          return;
        }
        final target = e.target;
        if (target == null || !target.isA<web.HTMLElement>()) return;
        _element = target as web.HTMLElement;
        _attribute = _element!.getAttribute('draggable');
        _element!.draggable = true;
        _pending = source;
        _pressPoint = _point(e);
        _pressClock = Stopwatch()..start();
        _warm(source.file);
        // Flutter prevents the default on its view-target pointerdown, which
        // suppresses native browser dragstart. Forward the same event fields
        // once to Flutter; its preventDefault applies only to this untrusted
        // copy, leaving the original browser default available for native DnD.
        e.stopImmediatePropagation();
        _replayingPointerDown = true;
        try {
          _element!.dispatchEvent(_CopiedPointerEvent('pointerdown', e));
        } finally {
          _replayingPointerDown = false;
        }
      }).toJS,
    );
    _listen(
      'dragstart',
      ((web.DragEvent e) {
        final source = _pending;
        final transfer = e.dataTransfer;
        if (source == null || transfer == null || e.target != _element) return;
        // Revalidate the live Flutter hit path before taking over its pointer.
        final liveSource = sourceAt(_pressPoint);
        if (liveSource?.id != source.id ||
            (source.file == null &&
                source.imageKey != null &&
                (!identical(liveSource?.imageKey, source.imageKey) ||
                    _images[source.imageKey]?.complete != true)) ||
            (_pressClock?.elapsed ?? Duration.zero) < source.hold) {
          e.preventDefault();
          _finish();
          return;
        }
        _active = source.id;
        _activeLocalDrags++;
        liveSource!.onStart();
        transfer.setData(_mime, source.id);
        transfer.setData(_originMime, _dragOrigin);
        final exported = _putExternal(transfer, liveSource);
        transfer.effectAllowed = exported ? 'copyMove' : 'move';
        if (_images[liveSource.imageKey] case final preview?
            when preview.complete) {
          transfer.setDragImage(
            preview,
            liveSource.hotspot.dx.round(),
            liveSource.hotspot.dy.round(),
          );
        } else {
          final preview = _fallbackPreview();
          transfer.setDragImage(preview, 18, 18);
        }
      }).toJS,
    );
    _listen(
      'dragover',
      ((web.DragEvent e) {
        final id = _active;
        if (id == null || !_hasInternalType(e)) return;
        final accepted = targetAt(id, _point(e), false);
        if (accepted) {
          e.preventDefault();
          e.dataTransfer!.dropEffect = 'move';
        }
      }).toJS,
    );
    _listen(
      'drop',
      ((web.DragEvent e) {
        final id = _active;
        if (id == null ||
            !_hasInternalType(e) ||
            e.dataTransfer!.getData(_mime) != id) {
          return;
        }
        // Consume our own drop once, never external file drops.
        e.preventDefault();
        targetAt(id, _point(e), true);
        _finish();
      }).toJS,
    );
    _listen(
      'dragend',
      ((web.Event e) {
        if (_warmFile == null) _warm(null);
        _finish();
      }).toJS,
    );
    _listen(
      'pointerup',
      ((web.Event e) {
        if (_active == null) _finish();
      }).toJS,
    );
    _listen(
      'pointercancel',
      ((web.Event e) {
        if (_active == null) _finish();
      }).toJS,
    );
    _listen(
      'blur',
      ((web.Event e) {
        // Pointer-down can focus Flutter's view and blur a descendant. The
        // browser still needs its draggable source on that same pointer.
        // Once started, the native drag can cross windows and return. Only a
        // drop or dragend (or explicit app cancellation) ends that session.
        if (e.target == web.window && _active == null) cancel();
      }).toJS,
      window: true,
    );
  }
  static const _mime = 'application/x-dongrannote-internal-note';
  static const _holdSlop = 8.0;
  final BrowserNoteDragSource? Function(Offset) sourceAt;
  final bool Function(String, Offset, bool) targetAt;
  final VoidCallback onEnd;
  final _listeners = <(web.EventTarget, String, JSFunction)>[];
  final _images = <Object, web.HTMLImageElement>{};
  bool _replayingPointerDown = false;
  BrowserNoteDragSource? _pending;
  Stopwatch? _pressClock;
  Offset _pressPoint = Offset.zero;
  DragFileOffer? _warming;
  DragFileOffer? _queuedFile;
  bool _readingFile = false;
  Timer? _warmTimer;
  web.File? _warmFile;
  String? _dragUrl;
  web.HTMLElement? _fallback;
  bool _disposed = false;
  String? _active, _attribute;
  web.HTMLElement? _element;
  bool _hasInternalType(web.DragEvent e) =>
      e.dataTransfer?.types.toDart.any((t) => t.toDart == _mime) ?? false;

  void _warm(DragFileOffer? offer) {
    if (_warming?.revision == offer?.revision) return;
    _warmTimer?.cancel();
    _warmTimer = null;
    _warmFile = null;
    _queuedFile = null;
    _warming = offer;
    if (offer == null) return;
    _warmTimer = Timer(const Duration(milliseconds: 200), () {
      _queuedFile = offer;
      unawaited(_readLatestFile());
    });
  }

  Future<void> _readLatestFile() async {
    if (_readingFile) return;
    _readingFile = true;
    try {
      while (!_disposed && _queuedFile != null) {
        final offer = _queuedFile!;
        _queuedFile = null;
        try {
          final bytes =
              await (offer.prefetch?.call(
                    () => !_disposed && identical(_warming, offer),
                  ) ??
                  offer.read());
          if (_disposed ||
              !identical(_warming, offer) ||
              bytes == null ||
              bytes.isEmpty ||
              bytes.length > 128 * 1024 * 1024) {
            continue;
          }
          final name = offer.name.replaceAll(
            RegExp(r'[:/\\\x00-\x1f<>"|?*]'),
            '_',
          );
          _warmFile = web.File(
            <JSAny>[bytes.toJS].toJS,
            name,
            web.FilePropertyBag(type: offer.mime),
          );
        } catch (_) {
          // A failed export still leaves in-app movement available.
        }
      }
    } finally {
      _readingFile = false;
    }
  }

  bool _putExternal(web.DataTransfer transfer, BrowserNoteDragSource source) {
    if (source.text case final text? when text.isNotEmpty) {
      transfer.setData('text/plain', text);
      return true;
    }
    final file = _warmFile;
    if (source.file == null ||
        source.file!.revision != _warming?.revision ||
        file == null) {
      return false;
    }
    transfer.items.add(file);
    final url = web.URL.createObjectURL(file);
    _dragUrl = url;
    transfer.setData('DownloadURL', '${file.type}:${file.name}:$url');
    return true;
  }

  web.HTMLElement _fallbackPreview() => _fallback ??= (() {
    final item = web.HTMLDivElement()..textContent = '▤';
    item.style.cssText =
        'position:fixed;left:0;top:0;z-index:-1;width:36px;height:36px;'
        'line-height:36px;text-align:center;color:white;background:#343e50;border-radius:5px;pointer-events:none';
    item.setAttribute('aria-hidden', 'true');
    web.document.body?.appendChild(item);
    return item;
  })();
  void _listen(String name, JSFunction listener, {bool window = false}) {
    final web.EventTarget target = window ? web.window : web.document;
    target.addEventListener(
      name,
      listener,
      web.AddEventListenerOptions(capture: true),
    );
    _listeners.add((target, name, listener));
  }

  void cacheImage(Object id, Uint8List png, Size size) {
    final image = web.HTMLImageElement()
      ..src = 'data:image/png;base64,${base64Encode(png)}'
      ..width = size.width.round()
      ..height = size.height.round()
      ..alt = '';
    image.setAttribute('aria-hidden', 'true');
    // A connected, preloaded offscreen image gives Chromium/Safari a concrete
    // CSS-size drag image without an HtmlElementView over the Flutter canvas.
    image.style
      ..position = 'fixed'
      ..left = '-10000px'
      ..top = '0'
      ..pointerEvents = 'none';
    _images.remove(id)?.remove();
    _images[id] = image;
    web.document.body?.appendChild(image);
  }

  void removeImage(Object id) {
    _images.remove(id)?.remove();
  }

  void _finish() {
    final hadSession = _pending != null || _active != null;
    if (_element case final element?) {
      if (_attribute == null) {
        element.removeAttribute('draggable');
      } else {
        element.setAttribute('draggable', _attribute!);
      }
    }
    _element = null;
    _attribute = null;
    _pending = null;
    _pressClock = null;
    if (_active != null) _activeLocalDrags--;
    _active = null;
    if (_dragUrl case final url?) {
      // Chromium may materialize a promised file just after dragend.
      Timer(const Duration(seconds: 30), () => web.URL.revokeObjectURL(url));
      _dragUrl = null;
    }
    if (hadSession) onEnd();
  }

  void cancel() {
    _warm(null);
    _finish();
  }

  void dispose() {
    _disposed = true;
    _warm(null);
    _finish();
    _fallback?.remove();
    for (final (target, name, listener) in _listeners) {
      target.removeEventListener(
        name,
        listener,
        web.EventListenerOptions(capture: true),
      );
    }
    _listeners.clear();
    for (final image in _images.values) {
      image.remove();
    }
    _images.clear();
  }
}
