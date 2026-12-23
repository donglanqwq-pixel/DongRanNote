import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'note_dialog_route.dart';
import 'toolbar_popover.dart';
import 'note_dialog.dart';
import '../data/encoded_image_size.dart';
import 'region_selection_painter.dart';
import '../core/models.dart' show fitPaperCrop;

Future<Rect?> showCropDialog(
  BuildContext context,
  Uint8List bytes, {
  Rect initial = const Rect.fromLTWH(0, 0, 1, 1),
  double? paperAspect,
  Rect? anchor,
  Rect? toolbar,
  Axis axis = Axis.horizontal,
}) => showNoteDialog<Rect>(
  context: context,
  anchor: anchor,
  toolbar: toolbar,
  axis: axis,
  builder: (_) =>
      CropDialog(bytes: bytes, initial: initial, paperAspect: paperAspect),
);

class CropDialog extends StatefulWidget {
  const CropDialog({
    super.key,
    required this.bytes,
    required this.initial,
    this.paperAspect,
  });
  final double? paperAspect;
  final Uint8List bytes;
  final Rect initial;
  @override
  State<CropDialog> createState() => _CropDialogState();
}

class _CropDialogState extends State<CropDialog> {
  late Rect crop = widget.initial;
  Rect? start;
  Offset? down;
  int handle = -1;
  double? aspect;
  double imageAspect = 1;
  ui.Image? preview;
  String? error;
  @override
  void initState() {
    super.initState();
    _loadPreview();
  }

  Future<void> _loadPreview() async {
    ui.Codec? codec;
    try {
      if (widget.bytes.isEmpty || widget.bytes.length > 64 * 1024 * 1024) {
        throw const FormatException('图片为空或超过 64 MB 导入上限');
      }
      final data = await imageDecodeBytes(widget.bytes);
      final source = await encodedImageSize(data);
      final width = source.width, height = source.height;
      if (width <= 0 || height <= 0 || width * height > 160000000) {
        throw const FormatException('图片分辨率超过安全上限');
      }
      final ratio = math.min(1.0, 1600 / math.max(width, height));
      codec = await ui.instantiateImageCodec(
        data,
        targetWidth: math.max(1, (width * ratio).floor()),
        targetHeight: math.max(1, (height * ratio).floor()),
      );
      final image = (await codec.getNextFrame()).image;
      if (!mounted) {
        image.dispose();
        return;
      }
      setState(() {
        preview = image;
        imageAspect = width / height;
        if (widget.paperAspect case final ratio?) {
          aspect = ratio;
          crop = fitPaperCrop(
            imageAspect: imageAspect,
            paperAspect: ratio,
            selection: widget.initial,
          );
        }
      });
    } catch (_) {
      if (mounted) {
        setState(() => error = '无法读取图片：格式不支持、文件损坏或超出安全上限。');
      }
    } finally {
      codec?.dispose();
    }
  }

  @override
  void dispose() {
    preview?.dispose();
    super.dispose();
  }

  void setAspect(double? value) {
    setState(() {
      aspect = value;
      if (value == null) return;
      final norm = value / imageAspect;
      var w = crop.width, h = crop.width / norm;
      if (h > 1) {
        h = 1;
        w = h * norm;
      }
      final center = crop.center;
      crop = Rect.fromLTWH(
        (center.dx - w / 2).clamp(0, 1 - w),
        (center.dy - h / 2).clamp(0, 1 - h),
        w,
        h,
      );
    });
  }

  // Fixed screen-space hit squares also extend beyond image-edge corners.
  static const double _handleInset = 22;
  final _previewKey = GlobalKey();

  int _cornerAt(Offset point, Size imageSize) {
    final corners = [
      crop.topLeft,
      crop.topRight,
      crop.bottomRight,
      crop.bottomLeft,
    ];
    var nearest = -1;
    var distance = double.infinity;
    for (var i = 0; i < corners.length; i++) {
      final center = Offset(
        _handleInset + corners[i].dx * imageSize.width,
        _handleInset + corners[i].dy * imageSize.height,
      );
      final delta = point - center;
      if (delta.dx.abs() <= _handleInset &&
          delta.dy.abs() <= _handleInset &&
          delta.distanceSquared < distance) {
        nearest = i;
        distance = delta.distanceSquared;
      }
    }
    return nearest;
  }

  void _finishDrag({bool cancel = false}) {
    if (cancel && start != null && mounted) setState(() => crop = start!);
    start = null;
    down = null;
    handle = -1;
  }

  void _updateCrop(Offset localPosition, Size imageSize) {
    if (start == null || down == null) return;
    final p = Offset(
      (localPosition.dx - _handleInset) / imageSize.width,
      (localPosition.dy - _handleInset) / imageSize.height,
    );
    final delta = p - down!;
    final s = start!;
    setState(() {
      if (handle < 0) {
        crop = Rect.fromLTWH(
          (s.left + delta.dx).clamp(0, 1 - s.width),
          (s.top + delta.dy).clamp(0, 1 - s.height),
          s.width,
          s.height,
        );
        return;
      }
      if (widget.paperAspect case final ratio?) {
        final left = handle == 0 || handle == 3;
        final top = handle < 2;
        final norm = ratio / imageAspect;
        final maxWidth = math.min(
          left ? s.right : 1 - s.left,
          (top ? s.bottom : 1 - s.top) * norm,
        );
        final dx = left ? -delta.dx : delta.dx;
        final dy = top ? -delta.dy : delta.dy;
        final change = (dx * norm + dy) / (norm * norm + 1) * norm;
        final width = (s.width + change).clamp(
          math.min(.03, maxWidth),
          maxWidth,
        );
        final height = width / norm;
        crop = Rect.fromLTRB(
          left ? math.max(0, s.right - width) : s.left,
          top ? math.max(0, s.bottom - height) : s.top,
          left ? s.right : math.min(1, s.left + width),
          top ? s.bottom : math.min(1, s.top + height),
        );
        return;
      }
      var l = s.left, t = s.top, r = s.right, b = s.bottom;
      if (handle == 0 || handle == 3) {
        l = (l + delta.dx).clamp(0, r - .03);
      } else {
        r = (r + delta.dx).clamp(l + .03, 1);
      }
      if (handle == 0 || handle == 1) {
        t = (t + delta.dy).clamp(0, b - .03);
      } else {
        b = (b + delta.dy).clamp(t + .03, 1);
      }
      if (aspect != null) {
        final h = (r - l) / (aspect! / imageAspect);
        if (handle < 2) {
          t = math.max(0, b - h);
        } else {
          b = math.min(1, t + h);
        }
        final w = (b - t) * (aspect! / imageAspect);
        if (handle == 0 || handle == 3) {
          l = math.max(0, r - w);
        } else {
          r = math.min(1, l + w);
        }
      }
      crop = Rect.fromLTRB(l, t, r, b);
    });
  }

  Widget _previewSlot(BuildContext context) {
    final content = switch ((error, preview)) {
      (final String message, _) => Center(
        heightFactor: 1,
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(message, style: const TextStyle(color: Colors.red)),
        ),
      ),
      (null, null) => const Center(
        heightFactor: 1,
        child: Padding(
          padding: EdgeInsets.all(32),
          child: CircularProgressIndicator(),
        ),
      ),
      (null, final ui.Image image) => LayoutBuilder(
        builder: (context, constraints) {
          final imageWidth = math.min(
            constraints.maxWidth - _handleInset * 2,
            (420 - _handleInset * 2) * imageAspect,
          );
          final imageSize = Size(imageWidth, imageWidth / imageAspect);
          Offset local(Offset global) =>
              (_previewKey.currentContext!.findRenderObject() as RenderBox)
                  .globalToLocal(global);
          void begin(DragStartDetails details) {
            final point = local(details.globalPosition);
            handle = _cornerAt(point, imageSize);
            start = crop;
            down = Offset(
              (point.dx - _handleInset) / imageSize.width,
              (point.dy - _handleInset) / imageSize.height,
            );
          }

          void configure(_CropDragRecognizer recognizer, bool corners) {
            recognizer.acceptImmediately = true;
            recognizer.allows = (event) {
              final point = local(event.position);
              final corner = _cornerAt(point, imageSize) >= 0;
              final inImage =
                  (const Offset(_handleInset, _handleInset) & imageSize)
                      .contains(point);
              return start == null &&
                  (corners
                      ? corner
                      : !corner &&
                            inImage &&
                            crop.contains(
                              Offset(
                                (point.dx - _handleInset) / imageSize.width,
                                (point.dy - _handleInset) / imageSize.height,
                              ),
                            ));
            };
            recognizer.dragStartBehavior = DragStartBehavior.down;
            recognizer.onStart = begin;
            recognizer.onUpdate = (details) =>
                _updateCrop(local(details.globalPosition), imageSize);
            recognizer.onEnd = (_) => _finishDrag();
            recognizer.onCancel = () => _finishDrag(cancel: true);
          }

          return Center(
            child: SizedBox(
              width: imageSize.width + _handleInset * 2,
              height: imageSize.height + _handleInset * 2,
              child: RawGestureDetector(
                key: _previewKey,
                behavior: HitTestBehavior.opaque,
                gestures: {
                  _CornerDragRecognizer:
                      GestureRecognizerFactoryWithHandlers<
                        _CornerDragRecognizer
                      >(
                        _CornerDragRecognizer.new,
                        (recognizer) => configure(recognizer, true),
                      ),
                  _CropDragRecognizer:
                      GestureRecognizerFactoryWithHandlers<_CropDragRecognizer>(
                        _CropDragRecognizer.new,
                        (recognizer) => configure(recognizer, false),
                      ),
                },
                child: Padding(
                  padding: const EdgeInsets.all(_handleInset),
                  child: Stack(
                    clipBehavior: Clip.none,
                    fit: StackFit.expand,
                    children: [
                      RawImage(image: image, fit: BoxFit.fill),
                      CustomPaint(painter: NoteRegionSelectionPainter(crop)),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    };
    return KeyedSubtree(
      key: const ValueKey('crop-preview-slot'),
      child: AnimatedSize(
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeInOutCubic,
        alignment: Alignment.topCenter,
        child: content,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => NoteDialog(
    width: 680,
    title: '裁剪图片',
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.paperAspect == null) ...[
          const Text('拖动四角调整区域，拖动内部移动选区。'),
          const SizedBox(height: 16),
        ],
        _previewSlot(context),
        const SizedBox(height: 16),
        if (widget.paperAspect == null)
          Wrap(
            spacing: 8,
            children: [
              for (final item in <(String, double?)>[
                ('自由', null),
                ('1:1', 1),
                ('4:3', 4 / 3),
                ('16:9', 16 / 9),
                ('原比例', imageAspect),
              ])
                ChoiceChip(
                  label: Text(item.$1),
                  selected: aspect == item.$2,
                  showCheckmark: false,
                  avatar: aspect == item.$2
                      ? const Icon(LucideIcons.check, size: 18)
                      : null,
                  onSelected: preview == null
                      ? null
                      : (_) => setAspect(item.$2),
                ),
            ],
          ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => setState(() {
          aspect = widget.paperAspect;
          crop = aspect == null
              ? const Rect.fromLTWH(0, 0, 1, 1)
              : fitPaperCrop(imageAspect: imageAspect, paperAspect: aspect!);
        }),
        child: const Text('重置裁剪'),
      ),
      TextButton(
        onPressed: () => closeToolbarPopover(context),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: preview == null
            ? null
            : () => closeToolbarPopover(context, crop),
        child: const Text('应用裁剪'),
      ),
    ],
  );
}

// Corner and selection-interior pointers resolve at down. Other preview
// pointers remain available to the containing panel for scrolling.
class _CropDragRecognizer extends PanGestureRecognizer {
  bool acceptImmediately = false;
  bool Function(PointerDownEvent)? allows;

  @override
  bool isPointerAllowed(PointerEvent event) =>
      event is PointerDownEvent &&
      (allows?.call(event) ?? false) &&
      super.isPointerAllowed(event);

  @override
  void handleEvent(PointerEvent event) {
    // Pan reports an accepted pointer cancellation through onEnd. Restore the
    // draft first, before the normal end callback clears its starting value.
    if (event is PointerCancelEvent) onCancel?.call();
    super.handleEvent(event);
  }

  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    if (acceptImmediately) resolve(GestureDisposition.accepted);
  }
}

class _CornerDragRecognizer extends _CropDragRecognizer {}
