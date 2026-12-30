import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show compute, kIsWeb;
import 'package:flutter/rendering.dart';
import 'package:image/image.dart' as img;
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../platform/clipboard_write.dart';
import 'common.dart';
import 'file_delivery_actions.dart';
import 'menu_motion.dart';
import 'note_dialog_route.dart';
import 'note_menu.dart' show NoteGlassSurface;
import 'region_selection_painter.dart';
import 'toolbar_metrics.dart';

const _screenshotPixelLimit = 24 * 1024 * 1024;

class NoteScreenshotHost extends StatefulWidget {
  const NoteScreenshotHost({super.key, required this.child});
  final Widget child;
  static bool available(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_ScreenshotScope>() != null;
  static Future<void> capture(
    BuildContext context, {
    GlobalKey? contentKey,
  }) async {
    final scope = context.getInheritedWidgetOfExactType<_ScreenshotScope>();
    if (scope != null) await scope.capture(context, contentKey);
  }

  @override
  State<NoteScreenshotHost> createState() => _NoteScreenshotHostState();
}

class _NoteScreenshotHostState extends State<NoteScreenshotHost> {
  final boundary = GlobalKey();
  bool _busy = false;
  Future<void> capture(BuildContext source, GlobalKey? contentKey) async {
    if (_busy) return;
    setState(() => _busy = true);
    ui.Image? image;
    try {
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || !source.mounted) return;
      final render = (contentKey ?? boundary).currentContext
          ?.findRenderObject();
      if (render is! RenderRepaintBoundary || render.size.isEmpty) return;
      final ratio = View.of(source).devicePixelRatio;
      if ((render.size.width * ratio).ceil() *
              (render.size.height * ratio).ceil() >
          _screenshotPixelLimit) {
        throw const FormatException('截图尺寸过大，请缩小窗口后重试');
      }
      image = await render.toImage(pixelRatio: ratio);
      if (!mounted || !source.mounted) return;
      final captured = image;
      await showNoteDialog<void>(
        context: source,
        barrierDismissible: false,
        useSafeArea: false,
        builder: (_) => NoteScreenshotDialog(image: captured),
      );
    } catch (error) {
      if (mounted && source.mounted) {
        showNotice(
          source,
          error is FormatException ? error.message : '截图失败，请重试',
        );
      }
    } finally {
      image?.dispose();
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => _ScreenshotScope(
    capture: capture,
    child: RepaintBoundary(key: boundary, child: widget.child),
  );
}

class _ScreenshotScope extends InheritedWidget {
  const _ScreenshotScope({required this.capture, required super.child});
  final Future<void> Function(BuildContext, GlobalKey?) capture;
  @override
  bool updateShouldNotify(_ScreenshotScope oldWidget) => false;
}

Rect screenshotPixelRegion(ui.Image image, Rect normalized) {
  if (!normalized.isFinite) throw const FormatException('截图区域无效');
  final crop = normalized.intersect(const Rect.fromLTWH(0, 0, 1, 1));
  if (crop.isEmpty) throw const FormatException('请先框选截图区域');
  // A physical edge can round-trip through logical coordinates as e.g.
  // 700.0000000000001. Keep real fractional coverage, including tiny crops.
  double edge(double value) {
    final nearest = value.roundToDouble();
    return (nearest - value).abs() < 1e-9 ? nearest : value;
  }

  (double, double) bounds(double start, double end) {
    final low = edge(start).floorToDouble(), high = edge(end).ceilToDouble();
    return low < high
        ? (low, high)
        : (start.floorToDouble(), end.ceilToDouble());
  }

  final (left, right) = bounds(
    crop.left * image.width,
    crop.right * image.width,
  );
  final (top, bottom) = bounds(
    crop.top * image.height,
    crop.bottom * image.height,
  );
  return Rect.fromLTRB(left, top, right, bottom);
}

Future<PreparedNoteFile> prepareScreenshot(ui.Image source, Rect crop) async {
  final pixels = screenshotPixelRegion(source, crop);
  if (pixels.width == source.width && pixels.height == source.height) {
    return _encodeScreenshot(source);
  }
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawImageRect(
    source,
    pixels,
    Offset.zero & pixels.size,
    Paint()..filterQuality = FilterQuality.none,
  );
  final picture = recorder.endRecording();
  ui.Image? image;
  try {
    image = await picture.toImage(pixels.width.toInt(), pixels.height.toInt());
    return await _encodeScreenshot(image);
  } finally {
    image?.dispose();
    picture.dispose();
  }
}

Future<PreparedNoteFile> _encodeScreenshot(ui.Image image) async {
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  if (data == null) throw StateError('无法生成截图');
  var bytes = Uint8List.sublistView(data);
  // Flat ink often compresses better without PNG prediction. Only try a
  // second encoding near the SDK's short-file threshold, off the UI isolate.
  const fastBytes = 1024 * 1024; // SDK direct-file quick follow-up, inclusive.
  if (!kIsWeb &&
      bytes.length > fastBytes &&
      bytes.length <= fastBytes * 3 &&
      image.width * image.height <= 2 * 1024 * 1024 &&
      image.colorSpace == ui.ColorSpace.sRGB) {
    try {
      final raw = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (raw != null) {
        final compact = await compute(_inkPng, (
          image.width,
          image.height,
          raw,
        ));
        if (compact != null && compact.length < bytes.length) bytes = compact;
      }
    } on Exception {
      // The original PNG is already valid, including when readback fails.
    }
  }
  final stamp = DateTime.now().toIso8601String().replaceAll(':', '-');
  return PreparedNoteFile(
    bytes: bytes,
    filename: '截图-$stamp.png',
    mimeType: 'image/png',
  );
}

Uint8List? _inkPng((int, int, ByteData) input) {
  final (width, height, rgba) = input;
  // rawRgba is premultiplied. Leave translucent crops to the engine.
  for (var i = 3; i < rgba.lengthInBytes; i += 4) {
    if (rgba.getUint8(i) != 255) return null;
  }
  final source = img.Image.fromBytes(
    width: width,
    height: height,
    numChannels: 4,
    bytes: rgba.buffer,
    bytesOffset: rgba.offsetInBytes,
  );
  return img.PngEncoder(filter: img.PngFilter.none, level: 5).encode(source);
}

class NoteScreenshotDialog extends StatefulWidget {
  const NoteScreenshotDialog({super.key, required this.image});
  final ui.Image image;
  @override
  State<NoteScreenshotDialog> createState() => _NoteScreenshotDialogState();
}

class _NoteScreenshotDialogState extends State<NoteScreenshotDialog> {
  Rect? selection, _start;
  Offset? _down;
  int? _pointer;
  int _handle = -1;
  bool _busy = false;
  PreparedNoteFile? _prepared;
  Rect? _preparedRegion;
  Offset _normalized(Offset point, Rect display) => Offset(
    ((point.dx - display.left) / display.width).clamp(0, 1),
    ((point.dy - display.top) / display.height).clamp(0, 1),
  );
  void _begin(PointerDownEvent event, Rect display) {
    if (!mounted ||
        _busy ||
        _pointer != null ||
        !display.contains(event.localPosition)) {
      return;
    }
    _pointer = event.pointer;
    _start = selection;
    _down = _normalized(event.localPosition, display);
    _handle = -1;
    final current = selection;
    if (current != null) {
      final corners = [
        current.topLeft,
        current.topRight,
        current.bottomRight,
        current.bottomLeft,
      ];
      var nearest = double.infinity;
      for (var i = 0; i < corners.length; i++) {
        final delta = Offset(
          (_down!.dx - corners[i].dx) * display.width,
          (_down!.dy - corners[i].dy) * display.height,
        );
        if (delta.dx.abs() <= 22 &&
            delta.dy.abs() <= 22 &&
            delta.distanceSquared < nearest) {
          nearest = delta.distanceSquared;
          _handle = i;
        }
      }
      if (_handle == -1 && current.contains(_down!)) _handle = 4;
    }
    setState(() {
      if (_handle == -1) selection = Rect.fromPoints(_down!, _down!);
    });
  }

  void _move(PointerMoveEvent event, Rect display) {
    if (!mounted || _busy || _pointer != event.pointer || _down == null) return;
    final point = _normalized(event.localPosition, display), start = _start;
    Rect next;
    if (_handle == -1 || start == null) {
      next = Rect.fromPoints(_down!, point);
    } else if (_handle == 4) {
      final delta = point - _down!;
      next = Rect.fromLTWH(
        (start.left + delta.dx).clamp(0, 1 - start.width),
        (start.top + delta.dy).clamp(0, 1 - start.height),
        start.width,
        start.height,
      );
    } else {
      final delta = point - _down!;
      var left = start.left,
          right = start.right,
          top = start.top,
          bottom = start.bottom;
      if (_handle == 0 || _handle == 3) {
        left = (left + delta.dx).clamp(
          0,
          math.max(0, right - 1 / widget.image.width),
        );
      } else {
        right = (right + delta.dx).clamp(
          math.min(1, left + 1 / widget.image.width),
          1,
        );
      }
      if (_handle < 2) {
        top = (top + delta.dy).clamp(
          0,
          math.max(0, bottom - 1 / widget.image.height),
        );
      } else {
        bottom = (bottom + delta.dy).clamp(
          math.min(1, top + 1 / widget.image.height),
          1,
        );
      }
      next = Rect.fromLTRB(left, top, right, bottom);
    }
    setState(() {
      selection = next;
      _prepared = null;
    });
  }

  void _clearGesture() {
    _pointer = null;
    _down = null;
    _start = null;
    _handle = -1;
  }

  void _reset() {
    if (!mounted || _busy) return;
    setState(() {
      selection = null;
      _prepared = null;
      _preparedRegion = null;
      _clearGesture();
    });
  }

  void _end(int pointer, {bool cancelled = false}) {
    if (!mounted || _pointer != pointer) return;
    setState(() {
      if (cancelled) {
        selection = _start;
        _prepared = null;
      }
      _clearGesture();
    });
  }

  Future<PreparedNoteFile?> _prepare(bool _) async {
    final region = selection;
    if (region == null || region.isEmpty) return null;
    if (_prepared != null && _preparedRegion == region) return _prepared;
    final file = await prepareScreenshot(widget.image, region);
    if (!mounted || selection != region) return null;
    _preparedRegion = region;
    return _prepared = file;
  }

  void _completeCapture() {
    if (mounted && ModalRoute.of(context)?.isCurrent == true) {
      // A successful operation completes the route; the busy back guard only
      // prevents premature cancellation while an operation is in flight.
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) => Actions(
    actions: {
      DismissIntent: CallbackAction<DismissIntent>(
        onInvoke: (_) {
          Navigator.of(context).maybePop();
          return null;
        },
      ),
    },
    child: Focus(
      autofocus: true,
      child: PopScope(
        canPop: !_busy,
        child: Semantics(
          label: '框选截图',
          scopesRoute: true,
          explicitChildNodes: true,
          namesRoute: true,
          child: Material(
            type: MaterialType.transparency,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final scale = math.min(
                  constraints.maxWidth / widget.image.width,
                  constraints.maxHeight / widget.image.height,
                );
                final size = Size(
                  widget.image.width * scale,
                  widget.image.height * scale,
                );
                final display = Alignment.center.inscribe(
                  size,
                  Offset.zero & constraints.biggest,
                );
                final valid =
                    selection != null &&
                    !selection!.isEmpty &&
                    _pointer == null;
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    const ColoredBox(color: Colors.black),
                    Positioned.fromRect(
                      rect: display,
                      child: ExcludeSemantics(
                        child: RawImage(image: widget.image, fit: BoxFit.fill),
                      ),
                    ),
                    Positioned.fill(
                      child: MouseRegion(
                        cursor: SystemMouseCursors.precise,
                        child: Listener(
                          key: const ValueKey('screenshot-selection-area'),
                          behavior: HitTestBehavior.opaque,
                          onPointerDown: (e) => _begin(e, display),
                          onPointerMove: (e) => _move(e, display),
                          onPointerUp: (e) => _end(e.pointer),
                          onPointerCancel: (e) =>
                              _end(e.pointer, cancelled: true),
                          child: Stack(
                            children: [
                              if (selection != null)
                                Positioned.fromRect(
                                  rect: display,
                                  child: CustomPaint(
                                    painter: NoteRegionSelectionPainter(
                                      selection!,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    Positioned.fill(
                      child: SafeArea(
                        minimum: const EdgeInsets.all(12),
                        child: Align(
                          alignment: Alignment.bottomCenter,
                          child: NoteGlassSurface(
                            radius: toolbarCornerRadius,
                            child: Padding(
                              padding: const EdgeInsets.all(12),
                              child: Wrap(
                                alignment: WrapAlignment.center,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                runSpacing: 8,
                                children: [
                                  IconButton(
                                    tooltip: '重新框选',
                                    icon: const Icon(
                                      LucideIcons.rotateCcw,
                                      size: 20,
                                    ),
                                    onPressed: _busy || selection == null
                                        ? null
                                        : _reset,
                                  ),
                                  NotePresence(
                                    visible: valid,
                                    axis: Axis.horizontal,
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                      ),
                                      child: FileDeliveryActions(
                                        prepare: _prepare,
                                        prepareOnDeviceSelection: true,
                                        iconsOnly: true,
                                        onSubmitted: _completeCapture,
                                        onShareHandoff: _completeCapture,
                                        onDelivered: (share) {
                                          if (!share) _completeCapture();
                                        },
                                        onCopy: () async {
                                          await publishClipboardSelection(
                                            token:
                                                'screenshot-${DateTime.now().microsecondsSinceEpoch}',
                                            renderPng: () async {
                                              final file = await _prepare(
                                                false,
                                              );
                                              if (file == null) {
                                                throw const FormatException(
                                                  '请先框选截图区域',
                                                );
                                              }
                                              return file.bytes;
                                            },
                                          );
                                          _completeCapture();
                                        },
                                        onBusyChanged: (value) {
                                          if (mounted) {
                                            setState(() => _busy = value);
                                          }
                                        },
                                      ),
                                    ),
                                  ),
                                  IconButton(
                                    tooltip: '关闭截图',
                                    icon: const Icon(LucideIcons.x, size: 20),
                                    onPressed: _busy
                                        ? null
                                        : () =>
                                              Navigator.of(context).maybePop(),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    ),
  );
}
