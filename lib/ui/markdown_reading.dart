import 'dart:async';
import 'dart:typed_data';

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../core/models.dart';
import '../core/paper_appearance.dart';
import '../data/markdown_paper.dart';
import 'note_menu.dart';

/// A split-local view of the imported manuscript. Keep the editing canvas
/// mounted at its original scale, with all its ink on the original sheets.
class MarkdownReadingView extends StatelessWidget {
  const MarkdownReadingView({
    super.key,
    required this.note,
    required this.page,
    required this.read,
    required this.font,
    required this.onFont,
    this.onCurtain,
    required this.onClose,
  });

  final Notebook note;
  final NotePage page;
  final Future<Uint8List> Function(String) read;
  final int font;
  final ValueChanged<int> onFont;
  final VoidCallback? onCurtain;
  final VoidCallback onClose;

  static List<PopupMenuEntry<int>> sizes(BuildContext context) => [
    for (final size in const [9, 10, 12, 14, 16, 18, 20])
      PopupMenuItem(value: size, child: Text('$size pt')),
  ];

  @override
  Widget build(BuildContext context) => Material(
    color: Theme.of(context).colorScheme.surface,
    child: SafeArea(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Row(
              children: [
                Expanded(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: NoteMenuButton<int>(
                      key: const ValueKey('reading-font'),
                      tooltip: '阅读字号',
                      isChoice: true,
                      currentValue: font,
                      itemBuilder: sizes,
                      onSelected: onFont,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(child: Text('$font pt')),
                          const Icon(LucideIcons.chevronDown, size: 16),
                        ],
                      ),
                    ),
                  ),
                ),
                if (onCurtain != null)
                  IconButton(
                    tooltip: '答案幕布',
                    onPressed: onCurtain,
                    icon: const Icon(LucideIcons.blinds, size: 19),
                  ),
                IconButton(
                  tooltip: '退出阅读',
                  onPressed: onClose,
                  icon: const Icon(LucideIcons.x, size: 19),
                ),
              ],
            ),
          ),
          Expanded(
            child: LayoutBuilder(
              builder: (_, bounds) =>
                  _ReadingBody(view: this, width: bounds.maxWidth),
            ),
          ),
        ],
      ),
    ),
  );
}

class _ReadingBody extends StatefulWidget {
  const _ReadingBody({required this.view, required this.width});
  final MarkdownReadingView view;
  final double width;

  @override
  State<_ReadingBody> createState() => _ReadingBodyState();
}

class _ReadingBodyState extends State<_ReadingBody> {
  final _paper = MarkdownPaper();
  final _scroll = ScrollController(keepScrollOffset: false);
  Timer? _debounce;
  List<NotePage> _pages = const [];
  bool _failed = false;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _layout();
  }

  @override
  void didUpdateWidget(_ReadingBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    final view = widget.view;
    if (view.font != oldWidget.view.font ||
        !identical(view.note.pages, oldWidget.view.note.pages)) {
      _layout();
    } else if (oldWidget.width != widget.width) {
      // Stretch the cached vector pages during a drag. Only wrap text once
      // the divider settles, rather than starting an isolate for every tick.
      _generation++;
      _debounce?.cancel();
      _debounce = Timer(const Duration(milliseconds: 120), _layout);
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _scroll.dispose();
    _paper.dispose();
    super.dispose();
  }

  Future<void> _layout() async {
    _debounce?.cancel();
    if (widget.width <= 0) return;
    final generation = ++_generation;
    final view = widget.view;
    // Body text is 12 pt in the source layout. Varying the logical line
    // width *before* scaling keeps headings and formulae in proportion.
    final size = Size(widget.width * 12 / view.font, markdownSize.height);
    try {
      final pages = await _paper.readingPages(
        view.note,
        size,
        pageId: view.page.id,
        read: view.read,
      );
      if (!mounted || generation != _generation) return;
      if (pages.isEmpty) {
        view.onClose();
        return;
      }
      final position = _scroll.hasClients ? _scroll.position : null;
      final fraction = position != null && position.maxScrollExtent > 0
          ? position.pixels / position.maxScrollExtent
          : null;
      setState(() {
        _pages = pages;
        _failed = false;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || generation != _generation || !_scroll.hasClients) {
          return;
        }
        final limit = _scroll.position.maxScrollExtent;
        // Enter near the source page and keep the reading progress when
        // changing size. Temporary page IDs don't identify the same text.
        final block = view.page.background.markdownRange!.firstBlock;
        final index = pages.indexWhere(
          (p) => p.background.markdownRange!.lastBlock >= block,
        );
        final target = fraction == null
            ? index * size.height * widget.width / size.width
            : fraction * limit;
        _scroll.jumpTo(target.clamp(0.0, limit));
      });
    } catch (_) {
      if (mounted && generation == _generation) setState(() => _failed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) {
      return Center(
        child: TextButton(onPressed: _layout, child: const Text('重新排版')),
      );
    }
    if (_pages.isEmpty || widget.width <= 0) {
      return const Center(child: CircularProgressIndicator());
    }
    return ListView.builder(
      key: const ValueKey('reading-scroll'),
      controller: _scroll,
      padding: EdgeInsets.zero,
      itemExtent: _pages.first.height * widget.width / _pages.first.width,
      itemCount: _pages.length,
      itemBuilder: (_, index) => _ReadingSheet(
        key: ObjectKey(_pages[index]),
        page: _pages[index],
        read: widget.view.read,
        paper: _paper,
      ),
    );
  }
}

class _ReadingSheet extends StatefulWidget {
  const _ReadingSheet({
    super.key,
    required this.page,
    required this.paper,
    required this.read,
  });
  final NotePage page;
  final MarkdownPaper paper;
  final Future<Uint8List> Function(String) read;

  @override
  State<_ReadingSheet> createState() => _ReadingSheetState();
}

class _ReadingSheetState extends State<_ReadingSheet> {
  late final _key = widget.paper.key(widget.page);
  late Future<MarkdownFrame> _frame = _load();

  Future<MarkdownFrame> _load() {
    widget.paper.pinned.add(_key);
    return widget.paper.load(
      widget.page,
      () => widget.read(widget.page.background.assetId!),
    );
  }

  @override
  void dispose() {
    widget.paper.pinned.remove(_key);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = paperDisplayColor(widget.page.background);
    return ColoredBox(
      color: Color(color),
      child: FutureBuilder<MarkdownFrame>(
        future: _frame,
        builder: (_, snapshot) {
          if (snapshot.hasError) {
            return Center(
              child: TextButton(
                onPressed: () => setState(() => _frame = _load()),
                child: const Text('重新加载'),
              ),
            );
          }
          final frame = snapshot.data;
          if (frame == null) return const SizedBox.expand();
          return CustomPaint(
            painter: _ReadingPainter(
              frame,
              widget.page.size,
              paperLightness(color) < .5,
            ),
          );
        },
      ),
    );
  }
}

class _ReadingPainter extends CustomPainter {
  const _ReadingPainter(this.frame, this.paper, this.dark);
  final MarkdownFrame frame;
  final Size paper;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / paper.width);
    frame.paint(canvas, paper, dark: dark, antialiasPageEdges: false);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_ReadingPainter old) =>
      frame != old.frame || dark != old.dark;
}
