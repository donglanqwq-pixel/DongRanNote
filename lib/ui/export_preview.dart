import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/gestures.dart';

import 'menu_motion.dart';

import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../core/models.dart';
import '../data/export_service.dart';

/// Lazily renders the selected export pages in their output order.
class ExportPreviewStrip extends StatefulWidget {
  const ExportPreviewStrip({
    super.key,
    required this.pages,
    required this.options,
    required this.render,
    this.emptyMessage = '所选页面没有可导出的内容',
  });

  final List<({int number, NotePage page})> pages;
  final ExportOptions options;
  final Future<Uint8List> Function(NotePage, ExportOptions) render;
  final String emptyMessage;

  @override
  State<ExportPreviewStrip> createState() => _ExportPreviewStripState();
}

class _ExportPreviewStripState extends State<ExportPreviewStrip> {
  final _scroll = ScrollController();
  final _queue = _PreviewQueue();

  @override
  void didUpdateWidget(covariant ExportPreviewStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldIds = oldWidget.pages.map((entry) => entry.page.id).join('\n');
    final newIds = widget.pages.map((entry) => entry.page.id).join('\n');
    if (oldIds != newIds) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scroll.hasClients) _scroll.jumpTo(0);
      });
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.pages.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 20),
        child: Text(widget.emptyMessage),
      );
    }
    return _PreviewQueueScope(
      queue: _queue,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final itemWidth = math.min(180.0, constraints.maxWidth * .8);
          final labelHeight = MediaQuery.textScalerOf(context).scale(14) * 1.5;
          return SizedBox(
            height: 220 + labelHeight + 24,
            child: ScrollConfiguration(
              behavior: ScrollConfiguration.of(context).copyWith(
                scrollbars: false,
                dragDevices: {
                  PointerDeviceKind.touch,
                  PointerDeviceKind.mouse,
                  PointerDeviceKind.stylus,
                  PointerDeviceKind.invertedStylus,
                  PointerDeviceKind.trackpad,
                },
              ),
              // The popover is already inside the safe area. A second bottom
              // inset would lift the horizontal thumb across the page labels.
              child: MediaQuery.removePadding(
                context: context,
                removeBottom: true,
                child: Scrollbar(
                  controller: _scroll,
                  thumbVisibility: true,
                  interactive: true,
                  scrollbarOrientation: ScrollbarOrientation.bottom,
                  child: ListView.builder(
                    key: const ValueKey('export-preview-pages'),
                    controller: _scroll,
                    scrollDirection: Axis.horizontal,
                    scrollCacheExtent: const ScrollCacheExtent.pixels(0),
                    itemExtent: itemWidth,
                    itemCount: widget.pages.length,
                    itemBuilder: (context, index) {
                      final entry = widget.pages[index];
                      return Padding(
                        key: ValueKey('export-preview-page-${entry.page.id}'),
                        padding: const EdgeInsets.fromLTRB(6, 0, 6, 16),
                        child: Column(
                          children: [
                            Expanded(
                              child: Center(
                                child: ExportPreview(
                                  page: entry.page,
                                  options: widget.options,
                                  render: widget.render,
                                ),
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              '第 ${entry.number} 页',
                              style: const TextStyle(fontSize: 14),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

// All visible tiles share one render/decode flight. Disposed or superseded
// requests are checked again when their turn arrives, before touching media.
class _PreviewQueue {
  Future<void> _tail = Future<void>.value();
  Future<void> run(Future<void> Function() task) =>
      _tail = _tail.then((_) => task());
}

class _PreviewQueueScope extends InheritedWidget {
  const _PreviewQueueScope({required this.queue, required super.child});
  final _PreviewQueue queue;
  @override
  bool updateShouldNotify(_PreviewQueueScope oldWidget) =>
      queue != oldWidget.queue;
}

/// A bounded, single-page preview of the current export appearance.
class ExportPreview extends StatefulWidget {
  const ExportPreview({
    super.key,
    required this.page,
    required this.options,
    required this.render,
  });

  final NotePage page;
  final ExportOptions options;
  final Future<Uint8List> Function(NotePage, ExportOptions) render;

  @override
  State<ExportPreview> createState() => _ExportPreviewState();
}

class _ExportPreviewState extends State<ExportPreview> {
  static const _debounce = Duration(milliseconds: 150);
  Timer? _timer;
  ({NotePage page, ExportOptions options, int revision})? _pending;
  int _revision = 0;
  bool _ready = false;
  bool _rendering = false;
  bool _loading = true;
  Uint8List? _bytes;
  String? _error;

  @override
  void initState() {
    super.initState();
    _schedule();
  }

  @override
  void didUpdateWidget(covariant ExportPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.page, widget.page) ||
        !_sameAppearance(oldWidget.options, widget.options)) {
      _schedule();
    }
  }

  static bool _sameAppearance(ExportOptions a, ExportOptions b) =>
      a.format == b.format &&
      a.includeBackground == b.includeBackground &&
      a.scale == b.scale &&
      a.quality == b.quality &&
      a.watermark == b.watermark &&
      a.watermarkText == b.watermarkText &&
      a.watermarkSize == b.watermarkSize &&
      a.watermarkMargin == b.watermarkMargin &&
      a.watermarkOpacity == b.watermarkOpacity &&
      a.paperTheme == b.paperTheme &&
      a.adaptInkLightness == b.adaptInkLightness &&
      a.adjustPdfBackground == b.adjustPdfBackground;

  void _schedule() {
    _timer?.cancel();
    _ready = false;
    _pending = (
      page: widget.page,
      options: widget.options,
      revision: ++_revision,
    );
    _loading = true;
    _error = null;
    _timer = Timer(_debounce, () {
      _ready = true;
      unawaited(_drain());
    });
  }

  Future<void> _drain() async {
    if (!mounted || _rendering || !_ready || _pending == null) return;
    final request = _pending!;
    _pending = null;
    _ready = false;
    _rendering = true;
    final queue = context
        .getInheritedWidgetOfExactType<_PreviewQueueScope>()
        ?.queue;
    if (queue == null) {
      await _renderRequest(request);
    } else {
      await queue.run(() => _renderRequest(request));
    }
  }

  Future<void> _renderRequest(
    ({NotePage page, ExportOptions options, int revision}) request,
  ) async {
    Uint8List? candidate;
    try {
      if (!mounted || request.revision != _revision) return;
      candidate = await widget.render(request.page, request.options);
      if (!mounted || request.revision != _revision) return;
      Object? decodeError;
      // Include decoding in the single flight: Image.memory reuses this cache
      // entry, rather than starting overlapping decodes for transient options.
      await precacheImage(
        MemoryImage(candidate),
        context,
        onError: (error, stack) => decodeError = error,
      );
      if (decodeError != null) throw decodeError!;
      if (!mounted || request.revision != _revision) return;
      setState(() {
        _bytes = candidate;
        _loading = false;
        _error = null;
      });
    } catch (error) {
      if (mounted && request.revision == _revision) {
        setState(() {
          _loading = false;
          _error = error.toString();
        });
      }
    } finally {
      if (candidate != null && !identical(candidate, _bytes)) {
        unawaited(MemoryImage(candidate).evict());
      }
      _rendering = false;
      if (mounted) unawaited(_drain());
    }
  }

  void _retry() => setState(_schedule);

  @override
  void dispose() {
    _timer?.cancel();
    _pending = null;
    _revision++;
    final bytes = _bytes;
    if (bytes != null) unawaited(MemoryImage(bytes).evict());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final ratio = widget.page.width / widget.page.height;
      final maxHeight = math.min(220.0, constraints.maxHeight);
      final width = math.min(constraints.maxWidth, maxHeight * ratio);
      final height = width / ratio;
      return Align(
        heightFactor: 1,
        child: SizedBox(
          width: width,
          height: height,
          child: ClipRRect(
            key: ValueKey('export-preview-paper-${widget.page.id}'),
            borderRadius: BorderRadius.circular(
              math.min(6, math.min(width, height) / 2),
            ),
            child: Stack(
              fit: StackFit.expand,
              children: [
                NoteContentTransition(
                  duration: const Duration(milliseconds: 120),
                  child: _bytes == null
                      ? const SizedBox.shrink()
                      : _PreviewImage(key: ObjectKey(_bytes), bytes: _bytes!),
                ),
                NotePresence(
                  visible: _loading,
                  child: Align(
                    alignment: Alignment.bottomRight,
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          semanticsLabel: '正在生成导出预览',
                        ),
                      ),
                    ),
                  ),
                ),
                NotePresence(
                  visible: _error != null,
                  child: Center(
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(_error ?? '', textAlign: TextAlign.center),
                          IconButton(
                            onPressed: _retry,
                            tooltip: '重试预览',
                            icon: const Icon(LucideIcons.refreshCw),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

// Keep the old cache entry until the content transition actually removes its image.
// Evicting at render completion would make an outgoing frame decode it again.
class _PreviewImage extends StatefulWidget {
  const _PreviewImage({super.key, required this.bytes});
  final Uint8List bytes;

  @override
  State<_PreviewImage> createState() => _PreviewImageState();
}

class _PreviewImageState extends State<_PreviewImage> {
  @override
  void dispose() {
    unawaited(MemoryImage(widget.bytes).evict());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox.expand(
    child: Image.memory(
      widget.bytes,
      fit: BoxFit.contain,
      gaplessPlayback: true,
      semanticLabel: '导出预览',
    ),
  );
}
