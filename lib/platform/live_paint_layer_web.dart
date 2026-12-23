import 'dart:async';
import 'dart:js_interop';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart' show PlatformViewHitTestBehavior;
import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;

@JS('noteInkLayer.draw')
external bool _draw(
  web.HTMLCanvasElement canvas,
  int w,
  int h,
  JSFunction finish,
);
@JS('noteInkLayer.warm')
external void _warm(web.HTMLCanvasElement canvas, int w, int h);
@JS('noteInkLayer.clear')
external void _clear(web.HTMLCanvasElement canvas);
@JS('noteInkLayer.release')
external void _release(web.HTMLCanvasElement canvas);

Future<bool>? _bridge;
Future<bool> _loadBridge() => _bridge ??= () {
  final ready = Completer<bool>();
  final script = web.HTMLScriptElement()
    ..src = Uri.parse(web.document.baseURI)
        .resolve('note_live_layer.js')
        .toString()
    ..onload = ((web.Event _) => ready.complete(true)).toJS
    ..onerror = ((web.Event _) => ready.complete(false)).toJS;
  web.document.head!.appendChild(script);
  return ready.future;
}();

/// Experiment: keep transient editing marks in their own compositor layer.
/// The ordinary build does not load JS or create a platform view.
class LivePaintLayer extends StatelessWidget {
  const LivePaintLayer({
    super.key,
    required this.painter,
    required this.hasContent,
    required this.canSeparate,
  });
  final CustomPainter painter;
  final bool Function() hasContent, canSeparate;
  @override
  Widget build(BuildContext context) =>
      const bool.fromEnvironment('NOTE_WEB_LIVE_LAYER')
      ? _Overlay(painter, hasContent, canSeparate)
      : CustomPaint(painter: painter);
}

class _Overlay extends StatefulWidget {
  const _Overlay(this.painter, this.hasContent, this.canSeparate);
  final CustomPainter painter;
  final bool Function() hasContent, canSeparate;
  @override
  State<_Overlay> createState() => _OverlayState();
}

class _OverlayState extends State<_Overlay> {
  web.HTMLCanvasElement? _canvas;
  bool _composited = false;
  int? _raf;
  bool _ready = false, _visible = false, _failed = false;
  double _ratio = 1;
  Size _size = Size.zero;

  @override
  void initState() {
    super.initState();
    widget.painter.addListener(_schedule);
    _loadBridge().then((ok) {
      if (mounted) setState(() => _ready = ok);
    });
  }

  @override
  void didUpdateWidget(_Overlay old) {
    super.didUpdateWidget(old);
    old.painter.removeListener(_schedule);
    widget.painter.addListener(_schedule);
    _schedule();
  }

  void _schedule() {
    if (_failed ||
        _canvas == null ||
        _raf != null ||
        (!_visible && !_composited && !widget.hasContent())) {
      return;
    }
    _raf = web.window.requestAnimationFrame(
      ((double _) {
        _raf = null;
        _paint();
      }).toJS,
    );
  }

  void _paint() {
    final el = _canvas;
    if (!mounted || el == null || _size.isEmpty) return;
    final hasMarks = widget.hasContent();
    final composite = hasMarks && !widget.canSeparate();
    if (composite != _composited) {
      if (composite && _visible) {
        _clear(el);
        _visible = false;
      }
      setState(() => _composited = composite);
    }
    if (composite) return;
    if (!hasMarks) {
      if (_visible) {
        _clear(el);
        setState(() => _visible = false);
      }
      return;
    }
    final recorder = ui.PictureRecorder(),
        canvas = Canvas(recorder)..scale(_ratio);
    widget.painter.paint(canvas, _size);
    final ok = _draw(
      el,
      (_size.width * _ratio).ceil(),
      (_size.height * _ratio).ceil(),
      (() => recorder.endRecording().dispose()).toJS,
    );
    if (ok) {
      if (!_visible) setState(() => _visible = true);
      return;
    }
    _release(el);
    _canvas = null;
    setState(() => _failed = true);
  }

  @override
  void dispose() {
    widget.painter.removeListener(_schedule);
    if (_raf != null) web.window.cancelAnimationFrame(_raf!);
    if (_canvas != null) _release(_canvas!);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_ready || _failed) return CustomPaint(painter: widget.painter);
    _ratio = View.of(context).devicePixelRatio;
    return LayoutBuilder(
      builder: (context, constraints) {
        _size = constraints.biggest;
        _schedule();
        return Stack(
          fit: StackFit.expand,
          children: [
            if (_composited) CustomPaint(painter: widget.painter),
            Offstage(
              offstage: !_visible,
              child: HtmlElementView.fromTagName(
                key: const ValueKey('live-canvas'),
                tagName: 'canvas',
                hitTestBehavior: PlatformViewHitTestBehavior.transparent,
                onElementCreated: (obj) {
                  final node = obj as web.HTMLCanvasElement;
                  _canvas = node;
                  node.classList.add('note-live-layer');
                  node.style
                    ..width = '100%'
                    ..height = '100%'
                    ..pointerEvents = 'none';
                  node.setAttribute('aria-hidden', 'true');
                  _warm(
                    node,
                    (_size.width * _ratio).ceil(),
                    (_size.height * _ratio).ceil(),
                  );
                  _schedule();
                },
              ),
            ),
          ],
        );
      },
    );
  }
}

