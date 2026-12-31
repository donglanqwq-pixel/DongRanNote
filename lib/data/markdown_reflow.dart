part of 'markdown_paper.dart';

typedef _SheetSource = ({Size paper, Size target, PageBackground bg});
typedef _FlowPage = ({MarkdownRange range, List<int>? start, List<int>? end});
typedef _FlowHeading = ({int block, String title, int level, int page});
typedef _LayoutResult = ({
  List<_FlowPage> pages,
  List<_FlowHeading> headings,
  _Document doc,
  PackedFormulas packed,
});

// Keep cuts made by deleting, duplicating or reordering sheets. A resize may
// only reflow a consecutive excerpt; it must not re-import the entire file.
bool _continues(NotePage previous, NotePage next) {
  final a = previous.background, b = next.background;
  if (b.kind != BackgroundKind.markdown ||
      b.markdownContinuous != a.markdownContinuous ||
      b.assetId != a.assetId ||
      b.sourcePage != a.sourcePage + 1) {
    return false;
  }
  final before = a.markdownRange!, after = b.markdownRange!;
  if (after == emptyMarkdownRange) return true;
  if (before == emptyMarkdownRange) return false;
  if (after.firstBlock == before.lastBlock + 1) {
    return after.firstLine == 0 &&
        b.markdownStart == null &&
        a.markdownEnd == null;
  }
  if (after.firstBlock != before.lastBlock) return false;
  if (a.markdownEnd != null && !listEquals(a.markdownEnd, b.markdownEnd)) {
    return false;
  }
  return (after.firstLine == before.endLine && previous.size == next.size) ||
      (b.markdownStart != null && after.firstLine == 0);
}

// Only parsed text and logical advances leave the worker. Formula pictures
// belong to the thread displaying a page, and survive both resize and undo.
Future<_LayoutResult> _layoutDocument(
  ({
    Uint8List bytes,
    List<_SheetSource> original,
    Size size,
    PackedFormulas cached,
  })
  request,
) async {
  final sizes = request.original;
  final continuous = sizes.isEmpty || sizes.first.bg.markdownContinuous;
  final doc = _parseDocument((request.bytes, continuous));
  final formulas = FormulaCache()..adopt(request.cached);
  final pages = <_FlowPage>[];
  final headings = <_FlowHeading>[];
  _Sheet paper() => _Sheet(
    pages.length < sizes.length ? sizes[pages.length].target : request.size,
    continuous,
  );

  var firstBlock = 0;
  var lastBlock = doc.rows.length - 1;
  List<int>? from, to;
  if (sizes.isNotEmpty) {
    final last = sizes.lastIndexWhere(
      (s) => s.bg.markdownRange != emptyMarkdownRange,
    );
    if (last < 0) {
      return (doc: doc, pages: pages, headings: headings, packed: _noFormulas);
    }
    final head = sizes.first, tail = sizes[last];
    final a = head.bg.markdownRange!, b = tail.bg.markdownRange!;
    firstBlock = a.firstBlock;
    lastBlock = b.lastBlock;
    if (lastBlock >= doc.rows.length) {
      throw const FormatException('Markdown 分页超出原文');
    }
    List<_Line> previousLines(_SheetSource source, int block) {
      final range = source.bg.markdownRange!;
      return doc.rows[block].layout(
        formulas,
        _Sheet(source.paper, continuous),
        start: block == range.firstBlock ? source.bg.markdownStart : null,
        end: block == range.lastBlock ? source.bg.markdownEnd : null,
      );
    }

    // A stored line number is meaningful only under its original line width.
    from = a.firstLine == 0
        ? head.bg.markdownStart
        : previousLines(head, firstBlock)[a.firstLine].offsets;
    final lines = previousLines(tail, lastBlock);
    to = b.endLine == lines.length
        ? tail.bg.markdownEnd
        : lines[b.endLine].offsets;
  }

  final watch = Stopwatch()..start();
  var sheet = paper();
  var remaining = sheet.height;
  _FlowPage? active;
  void finish() {
    if (active == null) return;
    if (pages.length >= 2000) {
      throw const FormatException('Markdown 排版超过 2000 页');
    }
    pages.add(active!);
    active = null;
    sheet = paper();
    remaining = sheet.height;
  }

  for (var i = firstBlock; i <= lastBlock; i++) {
    final row = doc.rows[i];
    var offset = i == firstBlock ? from : null;
    final limit = i == lastBlock ? to : null;
    List<_Line> layout() =>
        row.layout(formulas, sheet, start: offset, end: limit);
    var lines = layout();
    final total = lines.fold<double>(
      row.inset(sheet, continuation: offset != null) +
          row.inset(sheet, continuation: false),
      (v, l) => v + l.height,
    );
    final withNext =
        row.level > 0 ||
        row.header ||
        (row.calloutTitle && i < lastBlock && doc.rows[i + 1].band == row.band);
    // Flow text a line at a time, but keep a short heading with its content.
    final keepTogether = !continuous || withNext || row.table || row.property;
    if (active != null &&
        ((keepTogether &&
                total <= sheet.height &&
                total + (withNext ? 36 : 0) > remaining) ||
            lines.first.height +
                    row.inset(sheet, continuation: offset != null) +
                    row.inset(sheet, continuation: lines.length > 1) >
                remaining)) {
      finish();
      lines = layout();
    }
    if (row.level > 0 && offset == null) {
      final title = row.cells.single.toPlainText().trim();
      if (title.isNotEmpty) {
        headings.add((
          block: i,
          level: row.level,
          title: title,
          page: pages.length,
        ));
      }
    }
    var start = 0;
    while (start < lines.length) {
      remaining -= row.inset(sheet, continuation: start > 0 || offset != null);
      var end = start;
      while (end < lines.length &&
          lines[end].height +
                  row.inset(sheet, continuation: end + 1 < lines.length) <=
              remaining + .001) {
        remaining -= lines[end++].height;
      }
      remaining -= row.inset(sheet, continuation: end < lines.length);
      if (end == start) throw const FormatException('Markdown 行高超过纸张范围');
      final previousPage = active;
      active = (
        range: (
          firstBlock: active?.range.firstBlock ?? i,
          firstLine: active?.range.firstLine ?? start,
          lastBlock: i,
          endLine: end,
        ),
        start: previousPage == null ? offset : previousPage.start,
        end: limit,
      );
      if (end == lines.length) break;
      final previous = sheet.size;
      finish();
      if (sheet.size == previous) {
        start = end;
      } else {
        offset = lines[end].offsets;
        lines = layout();
        start = 0;
      }
    }
    remaining -= row.gap;
    if (kIsWeb && watch.elapsedMilliseconds >= 4) {
      await Future<void>.delayed(Duration.zero);
      watch.reset();
    }
  }
  finish();
  if (pages.isEmpty) throw const FormatException('Markdown 没有可排版的内容');
  if (headings.length > 10000) throw const FormatException('章节数量超过 10000');
  return (pages: pages, headings: headings, doc: doc, packed: formulas.pack());
}

class _ReflowedBook {
  _ReflowedBook(this.note) {
    void index(NoteChapter chapter) {
      (_chapters[chapter.pageId] ??= []).add(chapter);
      chapter.children.forEach(index);
    }

    note.chapters.forEach(index);
  }

  final Notebook note;
  final pages = <NotePage>[];
  final _chapters = <String, List<NoteChapter>>{};
  final _destinations = <String, String>{};

  void append(
    List<NotePage> old,
    _LayoutResult layout,
    List<_SheetSource> sizes,
    Size extraSize,
  ) {
    final start = pages.length;
    final source = old.first.background;
    final continuation = old.last;
    for (var i = 0; i < math.max(layout.pages.length, old.length); i++) {
      final existing = i < old.length;
      final base = existing
          ? old[i]
          : NotePage(id: newId('page'), background: continuation.background);
      final paper = existing ? sizes[i].target : extraSize;
      final slice = i < layout.pages.length ? layout.pages[i] : null;
      pages.add(
        base.resizeSource(paper.width, paper.height).copyWith(
          background: PageBackground(
            kind: BackgroundKind.markdown,
            color: base.background.color,
            theme: base.background.theme,
            assetId: source.assetId,
            sourcePage: source.sourcePage + i,
            markdownRange: slice?.range ?? emptyMarkdownRange,
            markdownContinuous: source.markdownContinuous,
            markdownStart: slice?.start,
            markdownEnd: slice?.end,
          ),
        ),
      );
    }

    // Move only existing source headings. Keep hand-created/renamed anchors
    // on their original paper and never recreate headings the user removed.
    var index = 0;
    for (final heading in layout.headings) {
      while (index + 1 < old.length &&
          old[index].background.markdownRange!.lastBlock < heading.block) {
        index++;
      }
      final anchors = _chapters[old[index].id];
      if (anchors == null) continue;
      final match = anchors.indexWhere(
        (c) => !c.manual && c.title == heading.title,
      );
      if (match >= 0) {
        final chapter = anchors.removeAt(match);
        _destinations[chapter.id] = pages[start + heading.page].id;
      }
    }

    // Never compact over a numbered annotation sheet, even if ALL its ink
    // currently lies outside the paper. Only discard unused trailing sheets.
    final minimum = start + math.max(1, layout.pages.length);
    while (pages.length > minimum) {
      final p = pages.last;
      if (p.objects.isNotEmpty || p.folds.isNotEmpty || p.faces.isNotEmpty ||
          p.bookmarked ||
          p.label.isNotEmpty ||
          (_chapters[p.id]?.isNotEmpty ?? false)) {
        break;
      }
      pages.removeLast();
    }
  }

  Notebook finish() {
    NoteChapter remap(NoteChapter chapter) => chapter.copyWith(
      pageId: _destinations[chapter.id],
      children: chapter.children.map(remap).toList(),
    );
    return note.copyWith(
      pages: pages,
      chapters: _destinations.isEmpty
          ? null
          : note.chapters.map(remap).toList(),
    );
  }
}
