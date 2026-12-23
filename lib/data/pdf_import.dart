import 'dart:ui';

import 'package:pdfrx/pdfrx.dart';

import '../core/models.dart';
import 'pdf_search_text.dart';

class PaperImportResult {
  PaperImportResult({
    required List<NotePage> pages,
    List<NoteChapter> chapters = const [],
    this.outlineWarning,
  }) : pages = List.unmodifiable(pages),
       chapters = List.unmodifiable(chapters);
  final List<NotePage> pages;
  final List<NoteChapter> chapters;
  final String? outlineWarning;
}

/// PDF destination page numbers are one-based; notebook references are IDs.
PaperImportResult mapPdfOutline(
  List<NotePage> pages,
  List<PdfOutlineNode> outline, {
  Map<int, String>? existingPageIds,
}) {
  var visited = 0;
  var incomplete = false;
  List<NoteChapter> map(List<PdfOutlineNode> nodes, int depth) {
    final result = <NoteChapter>[];
    for (final node in nodes) {
      if (visited >= 10000 || depth > 64) {
        incomplete = true;
        break;
      }
      visited++;
      final children = map(node.children, depth + 1);
      final page = node.dest?.pageNumber;
      final title = node.title.trim();
      final pageId = page == null || page < 1
          ? null
          : existingPageIds != null
          ? existingPageIds[page]
          : page <= pages.length
          ? pages[page - 1].id
          : null;
      if (pageId == null || title.isEmpty) {
        incomplete = true;
        result.addAll(children);
      } else {
        result.add(
          NoteChapter(
            id: newId('chapter'),
            title: title,
            pageId: pageId,
            children: children,
          ),
        );
      }
    }
    return result;
  }

  final chapters = map(outline, 0);
  return PaperImportResult(
    pages: pages,
    chapters: chapters,
    outlineWarning: incomplete ? 'PDF 部分目录无法读取，已保留可用章节。' : null,
  );
}

// Chromium's printed PDFs may have no outline or tagged heading information.
// Collect short, prominent lines using visual coordinates: text extraction
// order may put every body paragraph before the first heading.
typedef _Heading = ({
  int page,
  String title,
  double height,
  double top,
  bool numbered,
});

final _line = RegExp(r'[^\r\n]+');
final _number = RegExp(r'^\d+(?:[.\-–]\d+){2,}$');
final _letters = RegExp(r'[\p{L}\p{N}]', unicode: true);
final _punctuation = RegExp(r'[。！？；，,;!?]$|[=<>≤≥∫∑]|^\[|^\d+$');

List<_Heading> _pageHeadings(int page, PdfPageRawText raw, PdfPage source) {
  final text = raw.fullText;
  if (text.isEmpty || text.length > 100000) return [];
  final boxes = pdfCharacterBoundsUtf16(text, [
    for (final rect in raw.charRects) rect.toRect(page: source),
  ]);
  final sizes = [
    for (final box in boxes)
      if (!box.isEmpty && box.isFinite) box.height,
  ]..sort();
  if (sizes.length < 12) return [];
  // Use the upper middle rather than the mean: punctuation and subscripts
  // have much shorter ink boxes than typical body text.
  final body = sizes[(sizes.length * .65).floor()];
  final result = <_Heading>[];
  for (final m in _line.allMatches(text)) {
    final title = m[0]!.trim();
    if (title.isEmpty || title.length > 96 || _punctuation.hasMatch(title)) {
      continue;
    }
    final heights = <double>[];
    Rect? bounds;
    for (final letter in _letters.allMatches(m[0]!)) {
      final rect = boxes[m.start + letter.start];
      if (rect.isEmpty || !rect.isFinite) continue;
      heights.add(rect.height);
      bounds = bounds?.expandToInclude(rect) ?? rect;
    }
    if (heights.length < 2 || bounds == null) continue;
    heights.sort();
    final height = heights[heights.length ~/ 2];
    final numbered = _number.hasMatch(title);
    if (height < body * (numbered ? 1.03 : 1.23) ||
        bounds.height > height * 1.8) {
      continue;
    }
    if (bounds.left > source.width * .22 &&
        (bounds.center.dx - source.width / 2).abs() > source.width * .09) {
      continue;
    }
    result.add((
      page: page,
      title: title,
      height: height,
      top: bounds.top,
      numbered: numbered,
    ));
  }
  return result..sort((a, b) => a.top.compareTo(b.top));
}

Future<List<PdfOutlineNode>> readPdfOutline(
  PdfDocument document, {
  bool Function()? active,
}) async {
  final outline = await document.loadOutline();
  if (outline.isNotEmpty) return outline;
  return inferPdfOutline(document, active: active);
}

Future<List<PdfOutlineNode>> inferPdfOutline(
  PdfDocument document, {
  bool Function()? active,
}) async {
  final candidates = <_Heading>[];
  for (final page in document.pages) {
    if (active?.call() == false) return [];
    if (candidates.length >= 10000) break;
    try {
      final raw = await page.loadText();
      if (raw != null) {
        candidates.addAll(_pageHeadings(page.pageNumber, raw, page));
      }
    } on Exception {
      // A page without usable text does not invalidate headings on other pages.
      continue;
    }
  }
  // Suppress running headers and footers, not repeated section titles
  // (e.g. "Exercises" under different chapters).
  final margins = <(String, int), int>{};
  (String, int)? marginKey(_Heading h) {
    final height = document.pages[h.page - 1].height;
    if (h.top > height * .1 && h.top < height * .9) return null;
    return (h.title, (h.top / height * 100).round());
  }

  for (final h in candidates) {
    final key = marginKey(h);
    if (key != null) margins[key] = (margins[key] ?? 0) + 1;
  }
  candidates.removeWhere((h) => (margins[marginKey(h)] ?? 0) > 1);
  // Obsidian can print a file title immediately above the actual H1.
  // Only collapse equivalent lines; the filename alone can be the real H1.
  if (candidates.length >= 2 && candidates[1].page == 1) {
    String normalized(String title) => title
        .replaceFirst(RegExp(r'^\d+[_ .-]+'), '')
        .replaceAll(RegExp(r'[^\p{L}\p{N}]', unicode: true), '')
        .toLowerCase();
    final first = normalized(candidates[0].title);
    if (first.isNotEmpty && first == normalized(candidates[1].title)) {
      candidates.removeAt(0);
    }
  }
  final numbered = candidates.where((h) => h.numbered).length;
  final titles = candidates.where((h) => !h.numbered);
  if (titles.isEmpty) return [];
  final sizes = <double>[];
  for (final height
      in titles.map((h) => h.height).toList()..sort((a, b) => b.compareTo(a))) {
    if (sizes.isEmpty || height < sizes.last * .92) sizes.add(height);
  }
  final roots = <PdfOutlineNode>[];
  final stack = <(int, PdfOutlineNode)>[];
  for (final h in candidates) {
    if (h.numbered && numbered < 2) continue;
    final level = h.numbered
        ? sizes.length
        : sizes.indexWhere((s) => h.height >= s * .92);
    while (stack.isNotEmpty && stack.last.$1 >= level) {
      stack.removeLast();
    }
    final node = PdfOutlineNode(
      title: h.title,
      dest: PdfDest(h.page, PdfDestCommand.fit, null),
      children: [],
    );
    (stack.isEmpty ? roots : stack.last.$2.children).add(node);
    stack.add((level, node));
  }
  return roots;
}
