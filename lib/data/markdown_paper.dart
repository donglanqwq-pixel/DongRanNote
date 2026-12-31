import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:yaml/yaml.dart';

import '../core/models.dart';
import '../core/paper_space.dart';
import '../core/text_fonts.dart';
import 'markdown_formula.dart';
import 'pdf_search_text.dart';

part 'markdown_reflow.dart';
part 'markdown_obsidian.dart';

const markdownSize = Size(595, 842);
const PackedFormulas _noFormulas = {};

class _Sheet {
  _Sheet(this.size, this.continuous)
    : margin = math.min(36, size.shortestSide / 10);
  final Size size;
  final bool continuous;
  final double margin;
  double get verticalMargin => continuous ? 0 : margin;
  double get width => size.width - 2 * margin;
  double get height => size.height - 2 * verticalMargin;
}

class _MathSyntax extends md.InlineSyntax {
  _MathSyntax()
    : super(
        r'\$\$([\s\S]+?)\$\$|\$(?!\s)((?:\\.|[^$\\\n])*?(?:\\.|[^$\\\s]))\$',
        startCharacter: 36,
      );
  @override
  bool onMatch(md.InlineParser parser, Match match) {
    parser.addNode(
      md.Element.text(
        match[1] == null ? 'math' : 'displayMath',
        (match[1] ?? match[2]!).trim(),
      ),
    );
    return true;
  }
}

class _WikiSyntax extends md.InlineSyntax {
  _WikiSyntax() : super(r'\[\[([^\]\n]+)\]\]', startCharacter: 91);
  @override
  bool onMatch(md.InlineParser parser, Match match) {
    parser.addNode(md.Element.text('wiki', match[1]!.split('|').last));
    return true;
  }
}

class _MathSpan extends TextSpan {
  const _MathSpan(String value, this.display) : super(text: value);
  final bool display;
}

_Document _parseDocument((Uint8List, bool) input) {
  final (bytes, continuous) = input;
  final String source;
  try {
    source = utf8.decode(bytes);
  } on FormatException {
    throw const FormatException('请使用 UTF-8 编码的 Markdown 文件');
  }
  if (source.length > 100000) throw const FormatException('Markdown 超过 10 万字符');
  if (source.contains('\u0000')) throw const FormatException('Markdown 含无效字符');
  final doc = _Document();
  final body = continuous ? _readProperties(source, doc) : source;
  final nodes = md.Document(
    blockSyntaxes: [if (continuous) const _CalloutSyntax()],
    extensionSet: md.ExtensionSet.gitHubFlavored,
    inlineSyntaxes: [_MathSyntax(), _WikiSyntax()],
    encodeHtml: false,
  ).parse(body);
  doc.blocks(nodes, continuous: continuous);
  return doc;
}

const _ink = Color(0xff202a36);
const _accent = Color(0xff285887);
const _tint = Color(0xffeef3f8);
const _rule = Color(0xffc3d0dc);

TextSpan _inline(md.Node node) {
  if (node is! md.Element) return TextSpan(text: node.textContent);
  // No HTML execution, network loading or access to neighbouring files.
  if (node.tag == 'img') {
    return TextSpan(
      text: node.attributes['alt']?.isNotEmpty == true
          ? node.attributes['alt']
          : node.attributes['src'],
    );
  }
  if (node.tag == 'math' || node.tag == 'displayMath') {
    return _MathSpan(node.textContent, node.tag == 'displayMath');
  }
  if (node.tag == 'wiki') {
    return TextSpan(
      text: node.textContent,
      style: const TextStyle(color: _accent),
    );
  }
  if (node.tag == 'br') return const TextSpan(text: '\n');
  if (node.tag == 'input') {
    return TextSpan(
      text: node.attributes.containsKey('checked') ? '[x] ' : '[ ] ',
    );
  }
  final style = switch (node.tag) {
    'strong' => const TextStyle(fontWeight: FontWeight.bold),
    'em' => const TextStyle(fontStyle: FontStyle.italic),
    'del' => const TextStyle(decoration: TextDecoration.lineThrough),
    'a' => const TextStyle(
      color: _accent,
      decoration: TextDecoration.underline,
    ),
    'code' => const TextStyle(fontFamily: 'monospace', backgroundColor: _tint),
    _ => null,
  };
  return TextSpan(style: style, children: node.children?.map(_inline).toList());
}

class _Document {
  final rows = <_Row>[];
  void row(
    List<TextSpan> cells, {
    double indent = 0,
    bool quote = false,
    bool code = false,
    int level = 0,
    bool table = false,
    bool header = false,
  }) {
    rows.add(
      _Row(
        cells,
        indent: indent,
        quote: quote,
        code: code,
        level: level,
        table: table,
        header: header,
      ),
    );
  }

  void blocks(
    List<md.Node> nodes, {
    required bool continuous,
    int depth = 0,
    bool quote = false,
    String prefix = '',
  }) {
    final indent = math.min(depth, 10) * 15.0;
    final inline = <md.Node>[];
    void paragraph() {
      if (inline.isEmpty) return;
      row(
        [TextSpan(text: prefix, children: inline.map(_inline).toList())],
        indent: indent,
        quote: quote,
      );
      inline.clear();
      prefix = '';
    }

    for (final node in nodes) {
      final tag = node is md.Element ? node.tag : '';
      final children = node is md.Element
          ? node.children ?? const <md.Node>[]
          : const <md.Node>[];
      if (tag == 'p' ||
          tag == 'ul' ||
          tag == 'ol' ||
          tag == 'blockquote' ||
          tag == 'table' ||
          tag == 'pre' ||
          tag == 'hr' ||
          RegExp(r'^h[1-6]$').hasMatch(tag)) {
        paragraph();
      } else {
        inline.add(node);
        continue;
      }
      switch (tag) {
        case 'ul':
        case 'ol':
          var number =
              int.tryParse((node as md.Element).attributes['start'] ?? '') ?? 1;
          for (final item in children.whereType<md.Element>()) {
            blocks(
              item.children ?? [],
              continuous: continuous,
              depth: depth + 1,
              quote: quote,
              prefix: tag == 'ol' ? '${number++}.  ' : '•  ',
            );
          }
        case 'blockquote':
          final first = rows.length;
          final title = children.firstOrNull;
          final callout = title is md.Element && title.tag == 'callout';
          if (callout) {
            rows.add(
              _Row(
                [_inline(title)],
                indent: indent + 15,
                quote: true,
                calloutTitle: true,
              ),
            );
          }
          blocks(
            callout ? children.sublist(1) : children,
            continuous: continuous,
            depth: depth + 1,
            quote: true,
          );
          if (continuous) {
            final band = _QuoteBand(
              indent + 15,
              callout ? title.attributes['type'] : null,
            );
            for (var i = first; i < rows.length; i++) {
              rows[i].band ??= band;
              if (i + 1 < rows.length) rows[i].gap = 0;
            }
          }
        case 'pre':
          row(
            [
              TextSpan(
                text: node.textContent.trimRight().replaceAll('\t', '    '),
              ),
            ],
            indent: indent,
            code: true,
          );
        case 'table':
          for (final section in children.whereType<md.Element>()) {
            for (final tr in (section.children ?? []).whereType<md.Element>()) {
              final cells = (tr.children ?? []).map(_inline).toList();
              if (cells.length > 24) {
                throw const FormatException('Markdown 表格列数超过 24');
              }
              if (cells.isNotEmpty) {
                row(
                  cells,
                  table: true,
                  header: section.tag == 'thead',
                  indent: continuous && quote ? indent : 0,
                );
              }
            }
          }
          if (rows.isNotEmpty) rows.last.gap = 10;
        case 'hr':
          rows.add(
            _Row([], rule: true, indent: continuous && quote ? indent : 0),
          );
        default:
          row(
            [TextSpan(text: prefix, children: children.map(_inline).toList())],
            indent: indent,
            quote: quote,
            level: tag == 'p' ? 0 : int.parse(tag[1]),
          );
      }
      prefix = '';
    }
    paragraph();
  }
}

class _Row {
  _Row(
    this.cells, {
    this.indent = 0,
    this.quote = false,
    this.code = false,
    this.level = 0,
    this.table = false,
    this.header = false,
    this.rule = false,
    this.calloutTitle = false,
    this.property = false,
    this.checked,
  });
  _QuoteBand? band;
  final bool calloutTitle, property;
  final bool? checked;
  final List<TextSpan> cells;
  final bool quote, code, table, header, rule;
  final int level;
  final double indent;
  late double gap = table
      ? 0
      : level > 0
      ? 10
      : 7;
  double get pad => property
      ? 4
      : table
      ? 5
      : code || quote
      ? 9
      : 0;
  double get size => level > 0
      ? [0.0, 23.0, 18.0, 15.0, 14.0, 13.0, 12.0][level]
      : code || table
      ? 10.5
      : 12;
  double leftIndent(_Sheet sheet) => math.min(indent, sheet.width * .65);
  double cellWidth(_Sheet sheet) =>
      (sheet.width - leftIndent(sheet)) / math.max(1, cells.length);
  double padding(_Sheet sheet) =>
      math.min(pad, math.min(cellWidth(sheet) * .25, sheet.height * .1));

  // A page cut is not a paragraph boundary. Only the outside of a continued
  // quote gets a vertical inset; the text keeps the same horizontal origin.
  double inset(_Sheet sheet, {required bool continuation}) {
    final pad = padding(sheet);
    if (band == null) return pad;
    return continuation ? 0 : math.min(5, pad);
  }

  // A long paragraph can span dozens of pages. A width change restarts the
  // line layout at a source boundary, not a line number in the old layout.
  List<_Line>? _lines;
  Size? _size;
  List<int>? _start, _end;
  bool _partial = false;
  List<_Line> layout(
    FormulaCache cache,
    _Sheet sheet, {
    List<int>? start,
    List<int>? end,
    int? throughLine,
  }) {
    final same =
        _size == sheet.size &&
        listEquals(_start, start) &&
        listEquals(_end, end);
    final lines = same ? _lines : null;
    if (lines != null &&
        (!_partial || throughLine != null && throughLine < lines.length)) {
      return lines;
    }
    // A saved page already tells us where to stop. Keep one unfinished line
    // for its continuation; earlier page slices never include that line.
    final resume = lines?.removeLast().offsets;
    _partial = false;
    final result = _layout(
      cache,
      sheet,
      resume ?? start,
      end,
      lines ?? [],
      cells.length == 1 ? throughLine : null,
    );
    _size = sheet.size;
    _start = start;
    _end = end;
    return _lines = result;
  }

  List<_Line> _layout(
    FormulaCache cache,
    _Sheet sheet,
    List<int>? start,
    List<int>? end,
    List<_Line> result,
    int? throughLine,
  ) {
    if (rule) return [_Line(4, 3, const [])];
    final firstLine = result.length;
    final pad = padding(sheet);
    final cellWidth = this.cellWidth(sheet);
    final usableHeight = sheet.height - 2 * pad;
    final size = math.min(this.size, usableHeight / 1.6);
    final offsets = List.filled(cells.length, 0);
    final style = noteTextStyle(
      storedFamily: code ? 'monospace' : 'sans-serif',
      fontSize: size,
      color: calloutTitle
          ? band!.accent
          : quote && band?.type == null
          ? _accent
          : _ink,
      fontWeight: header || level > 0 || calloutTitle
          ? FontWeight.bold
          : FontWeight.normal,
    );
    for (var c = 0; c < cells.length; c++) {
      final column = property ? sheet.width * .26 : cellWidth;
      final available =
          (property && c == 1 ? sheet.width - column : column) - 2 * pad;
      final left = leftIndent(sheet) + c * column + pad;
      final first = start?[c] ?? 0;
      final limit = end?[c];
      var cursor = 0;
      var n = firstLine;
      var x = 0.0;
      _Line current() {
        if (n == result.length) {
          // Leave room for the full CJK ascent when a line starts at y=0.
          final ascent = sheet.continuous ? 1.2 : 1.12;
          result.add(
            _Line(size * ascent, size * (1.6 - ascent), List.of(offsets)),
          );
        }
        return result[n];
      }

      void newline() {
        n++;
        x = 0;
        current().offsets[c] = cursor;
      }

      current().offsets[c] = first;
      void visit(TextSpan part, TextStyle parent) {
        if (throughLine != null && n >= throughLine) {
          _partial = true;
          return;
        }
        final local = parent.merge(part.style);
        if (part is _MathSpan && part.text!.isNotEmpty) {
          final source = part.text!;
          final display = part.display;
          final after = cursor + source.length;
          if (cursor < first || (limit != null && cursor >= limit)) {
            cursor = after;
            return;
          }
          final layout = cache.measure(source, display);
          final formulaHeight = usableHeight - math.min(8.0, usableHeight * .3);
          final preferred = math.min(
            size * (display ? 1.3 : 1.12),
            math.min(
              available / math.max(.01, layout.width),
              formulaHeight / math.max(.01, layout.height + layout.depth),
            ),
          );
          if (x > 0 && (display || x + layout.width * preferred > available)) {
            newline();
          }
          // A tall numerator and a deep denominator may belong to different
          // runs on the same line. Leave space for both sides of its baseline.
          final line = current();
          final gap = math.min(3.0, usableHeight * .1);
          final above = usableHeight - line.below - gap;
          final below = usableHeight - line.above - gap;
          final em = math.min(
            preferred,
            math.min(
              above / math.max(.01, layout.height),
              below / math.max(.01, layout.depth),
            ),
          );
          final w = layout.width * em;
          line.above = math.max(line.above, layout.height * em + gap);
          line.below = math.max(line.below, layout.depth * em + gap);
          line.runs.add(
            _Run(
              source,
              left + (display ? (available - w) / 2 : x),
              w,
              local,
              em: em,
              display: display,
            ),
          );
          x = display ? available : x + w;
          cursor = after;
          return;
        }
        final mono = local.fontFamily == noteFontFamily('monospace');
        final value = (part.text ?? '').replaceAll('\t', '    ');
        final after = cursor + value.length;
        final from = (first - cursor).clamp(0, value.length);
        final to = ((limit ?? after) - cursor).clamp(from, value.length);
        cursor += from;
        for (final token in _tokens.allMatches(value.substring(from, to))) {
          final word = token[0]!;
          if (word == '\n') {
            cursor++;
            if (cursor != limit) newline();
            continue;
          }
          if (word.length > 1 && word.length < 128 && x > 0) {
            final w = word.runes.fold<double>(
              0,
              (sum, r) => sum + _advance(r, mono) * size,
            );
            if (x + w > available && w <= available) newline();
          }
          for (final rune in word.runes) {
            final w = math.min(available, _advance(rune, mono) * size);
            if (x > 0 && x + w > available) newline();
            final runs = current().runs;
            final prev = runs.lastOrNull;
            final glyph = String.fromCharCode(rune);
            if (x > 0 &&
                prev != null &&
                prev.em == null &&
                prev.style == local) {
              prev.text += glyph;
              prev.width += w;
            } else {
              runs.add(_Run(glyph, left + x, w, local));
            }
            x += w;
            cursor += glyph.length;
          }
        }
        cursor = after;
        for (final child in part.children ?? const <InlineSpan>[]) {
          visit(child as TextSpan, local);
          if (_partial) break;
        }
      }

      visit(cells[c], style);
      // A short cell has already finished when a longer neighbour wraps.
      offsets[c] = cursor;
      for (var j = n + 1; j < result.length; j++) {
        result[j].offsets[c] = cursor;
      }
    }
    return result;
  }

  // Logical advances, independent of installed system fonts. A run is shaped
  // only when its page is requested and fitted into the measured line.
  static final _tokens = RegExp(r'[!-~]+|.', unicode: true, dotAll: true);
  static double _advance(int rune, bool mono) {
    if (rune >= 0x2e80) return 1;
    if (mono) return .61;
    if (rune == 32) return .3;
    if ('ilI.,:;!|\'()'.contains(String.fromCharCode(rune))) return .29;
    if ('MmWw@%'.contains(String.fromCharCode(rune))) return .85;
    return rune >= 65 && rune <= 90 ? .66 : .55;
  }
}

class _Run {
  _Run(
    this.text,
    this.x,
    this.width,
    this.style, {
    this.em,
    this.display = false,
  });
  String text;
  final double x;
  double width;
  final TextStyle style;
  final double? em;
  final bool display;
}

typedef _PageSlice = ({
  _Row row,
  Iterable<_Line> lines,
  double before,
  double after,
  bool continues,
});

class _Line {
  _Line(this.above, this.below, this.offsets);
  final List<int> offsets;
  double above, below;
  double get height => above + below;
  final runs = <_Run>[];
}

// Only the original UTF-8 asset and compact page boundaries persist.
typedef MarkdownHeading = ({int level, String title, int page});
typedef MarkdownPlan = ({
  List<MarkdownRange> pages,
  List<MarkdownHeading> headings,
});

class MarkdownFrame {
  MarkdownFrame._(this.picture, this._rows, this._sheet);
  final ui.Picture picture;
  final List<_PageSlice> _rows;
  final _Sheet _sheet;

  // Use the original line breaks, but only query glyph bounds for a search.
  late final PdfSearchText search = MarkdownPaper._compose(_rows, _sheet)!;

  void paint(
    Canvas canvas,
    Size size, {
    bool dark = false,
    bool antialiasPageEdges = true,
  }) {
    canvas.save();
    canvas.clipRect(Offset.zero & size, doAntiAlias: antialiasPageEdges);
    if (dark) {
      // All document colours (including formulaInk) have R <= G <= B.
      // HSL lightness inversion therefore adds 255 - R - B to each channel.
      canvas.saveLayer(
        Offset.zero & size,
        Paint()
          ..colorFilter = const ColorFilter.matrix([
            0,
            0,
            -1,
            0,
            255,
            -1,
            1,
            -1,
            0,
            255,
            -1,
            0,
            0,
            0,
            255,
            0,
            0,
            0,
            1,
            0,
          ]),
      );
    }
    canvas.drawPicture(picture);
    if (dark) canvas.restore();
    canvas.restore();
  }
}

class MarkdownPaper {
  final formulas = FormulaCache();
  final _sources = <(String, bool), Future<_Document>>{};
  final _frames = <String, MarkdownFrame>{};
  final _pending = <String, Future<MarkdownFrame>>{};
  Set<String> pinned = {};
  bool _closed = false;
  Future<_Document> _source(
    PageBackground bg,
    Future<Uint8List> Function() read,
  ) {
    final id = (bg.assetId!, bg.markdownContinuous);
    if (_closed) throw StateError('资源管理器已关闭');
    final cached = _sources.remove(id);
    if (cached != null) return _sources[id] = cached;
    if (_sources.length >= 3) _sources.remove(_sources.keys.first);
    final pending = read().then(
      (bytes) => compute(_parseDocument, (bytes, bg.markdownContinuous)),
    );
    _sources[id] = pending;
    return pending.onError((Object error, StackTrace stack) {
      if (identical(_sources[id], pending)) _sources.remove(id);
      Error.throwWithStackTrace(error, stack);
    });
  }

  Future<({String assetId, MarkdownPlan plan})> importSource(
    Uint8List bytes,
    Future<String> Function() store,
  ) async {
    if (bytes.length > 400000) {
      throw const FormatException('Markdown 超过 10 万字符');
    }
    final prepared = await compute(_layoutDocument, (
      bytes: bytes,
      original: const <_SheetSource>[],
      size: markdownSize,
      cached: _noFormulas,
    ), debugLabel: 'Markdown pagination');
    if (_closed) throw StateError('资源管理器已关闭');
    final assetId = await store();
    if (!_closed) _remember((assetId, true), prepared);
    final plan = (
      pages: [for (final p in prepared.pages) p.range],
      headings: [
        for (final h in prepared.headings)
          (title: h.title, level: h.level, page: h.page),
      ],
    );
    return (assetId: assetId, plan: plan);
  }

  void _remember((String, bool) assetId, _LayoutResult prepared) {
    _sources.remove(assetId);
    if (_sources.length >= 3) _sources.remove(_sources.keys.first);
    _sources[assetId] = Future.value(prepared.doc);
    formulas.adopt(prepared.packed);
  }

  /// Pick up a library import without reading and parsing the same asset again.
  void reuseSource(MarkdownPaper library, PageBackground background) {
    final id = (background.assetId!, background.markdownContinuous);
    final source = library._sources[id];
    if (source == null) return;
    _sources[id] = source;
    formulas.reuseLayouts(library.formulas);
  }

  /// Rewrap the source while handwritten objects stay on numbered sheets.
  /// Pass a page ID to change just that sheet's size, or omit it for the book.
  Future<Notebook> reflow(
    Notebook note,
    Size size, {
    String? pageId,
    required Future<Uint8List> Function(String) read,
  }) async {
    final output = _ReflowedBook(note);
    for (var i = 0; i < note.pages.length;) {
      final page = note.pages[i];
      if (page.background.kind != BackgroundKind.markdown) {
        output.pages.add(page);
        i++;
        continue;
      }
      final first = i++;
      while (i < note.pages.length &&
          _continues(note.pages[i - 1], note.pages[i])) {
        i++;
      }
      final section = note.pages.sublist(first, i);
      bool resize(NotePage p) => pageId == null || p.id == pageId;
      if (!section.any((p) => resize(p) && p.sourceSize != size)) {
        output.pages.addAll(section);
        continue;
      }
      final source = page.background.assetId!;
      final original = [
        for (final p in section)
          (paper: p.sourceSize, target: resize(p) ? size : p.sourceSize, bg: p.background),
      ];
      final extraSize = pageId == null ? size : section.last.sourceSize;
      final bytes = await read(source);
      if (_closed) throw StateError('资源管理器已关闭');
      final prepared = await compute(_layoutDocument, (
        bytes: bytes,
        original: original,
        size: extraSize,
        cached: formulas.pack(),
      ), debugLabel: 'Markdown reflow');
      if (_closed) throw StateError('资源管理器已关闭');
      _remember((source, page.background.markdownContinuous), prepared);
      output.append(section, prepared, original, extraSize);
    }
    return output.finish();
  }

  /// Paginate only the selected consecutive excerpt for a reading viewport.
  /// The returned sheets share the source asset, but contain no annotations.
  Future<List<NotePage>> readingPages(
    Notebook note,
    Size size, {
    required String pageId,
    required Future<Uint8List> Function(String) read,
  }) async {
    final index = note.pages.indexWhere((page) => page.id == pageId);
    if (index < 0 ||
        note.pages[index].background.kind != BackgroundKind.markdown) {
      return [];
    }
    var first = index;
    var last = index + 1;
    while (first > 0 && _continues(note.pages[first - 1], note.pages[first])) {
      first--;
    }
    while (last < note.pages.length &&
        _continues(note.pages[last - 1], note.pages[last])) {
      last++;
    }
    final section = note.pages.sublist(first, last);
    final source = section.first.background;
    final bytes = await read(source.assetId!);
    if (_closed) throw StateError('资源管理器已关闭');
    final prepared = await compute(_layoutDocument, (
      bytes: bytes,
      original: [
        for (final page in section)
          (paper: page.sourceSize, target: size, bg: page.background),
      ],
      size: size,
      cached: formulas.pack(),
    ), debugLabel: 'Markdown reading pagination');
    if (_closed) throw StateError('资源管理器已关闭');
    _remember((source.assetId!, source.markdownContinuous), prepared);
    return [
      for (var i = 0; i < prepared.pages.length; i++)
        NotePage(
          id: i < section.length ? section[i].id : newId('reading-page'),
          width: size.width,
          height: size.height,
          background: PageBackground(
            kind: BackgroundKind.markdown,
            color: section[math.min(i, section.length - 1)].background.color,
            theme: section[math.min(i, section.length - 1)].background.theme,
            assetId: source.assetId,
            sourcePage: source.sourcePage + i,
            markdownRange: prepared.pages[i].range,
            markdownContinuous: source.markdownContinuous,
            markdownStart: prepared.pages[i].start,
            markdownEnd: prepared.pages[i].end,
          ),
        ),
    ];
  }

  String key(NotePage page) {
    final bg = page.background;
    return 'markdown:${bg.assetId}:${bg.sourcePage}:${page.width}x${page.sourceHeight}:'
        '${bg.markdownContinuous}:${bg.markdownRange}:${bg.markdownStart}:${bg.markdownEnd}';
  }

  MarkdownFrame? cached(NotePage page) {
    final id = key(page);
    final found = _frames.remove(id);
    if (found != null) _frames[id] = found;
    return found;
  }

  Future<MarkdownFrame> load(NotePage page, Future<Uint8List> Function() read) {
    final value = cached(page);
    if (value != null) return Future.value(value);
    final id = key(page);
    return _pending.putIfAbsent(id, () async {
      try {
        final doc = await _source(page.background, read);
        if (_closed) throw StateError('资源管理器已关闭');
        final sheet = _Sheet(page.sourceSize, page.background.markdownContinuous);
        final rows = _slice(doc, page.background, sheet);
        final keys = <FormulaKey>{
          for (final part in rows)
            for (final line in part.lines)
              for (final run in line.runs)
                if (run.em != null) (run.text, run.display),
        };
        if (keys.isNotEmpty) await formulas.preload(keys);
        if (_closed) throw StateError('资源管理器已关闭');
        final recorder = ui.PictureRecorder();
        try {
          _compose(
            rows,
            sheet,
            drawing: (canvas: Canvas(recorder), formulas: formulas),
          );
        } catch (_) {
          recorder.endRecording().dispose();
          rethrow;
        }
        final frame = MarkdownFrame._(recorder.endRecording(), rows, sheet);
        _frames[id] = frame;
        while (_frames.length > 16) {
          final discard = _frames.keys
              .where((k) => k != id && !pinned.contains(k))
              .firstOrNull;
          if (discard == null) break;
          _frames.remove(discard)?.picture.dispose();
        }
        return frame;
      } finally {
        _pending.remove(id);
      }
    });
  }

  Future<PdfSearchText> search(
    NotePage page,
    Future<Uint8List> Function() read,
  ) async {
    final frame = cached(page);
    if (frame != null) return frame.search;
    final doc = await _source(page.background, read);
    if (_closed) throw StateError('资源管理器已关闭');
    final sheet = _Sheet(page.sourceSize, page.background.markdownContinuous);
    return _compose(_slice(doc, page.background, sheet), sheet)!;
  }

  List<_PageSlice> _slice(_Document doc, PageBackground bg, _Sheet sheet) {
    final range = bg.markdownRange!;
    if (range == emptyMarkdownRange) return [];
    if (range.lastBlock >= doc.rows.length) {
      throw const FormatException('Markdown 分页超出原文');
    }
    final slices = <_PageSlice>[];
    for (var i = range.firstBlock; i <= range.lastBlock; i++) {
      final row = doc.rows[i];
      final lines = row.layout(
        formulas,
        sheet,
        start: i == range.firstBlock ? bg.markdownStart : null,
        end: i == range.lastBlock ? bg.markdownEnd : null,
        throughLine: i == range.lastBlock ? range.endLine : null,
      );
      final start = i == range.firstBlock ? range.firstLine : 0;
      final end = i == range.lastBlock ? range.endLine : lines.length;
      if (end > lines.length || start >= end) {
        throw const FormatException('Markdown 行范围无效');
      }
      final continues =
          row.band != null &&
          i == range.lastBlock &&
          (end < lines.length ||
              i + 1 < doc.rows.length && doc.rows[i + 1].band == row.band);
      slices.add((
        row: row,
        lines: lines.getRange(start, end),
        before: row.inset(
          sheet,
          continuation:
              start > 0 || i == range.firstBlock && bg.markdownStart != null,
        ),
        after: row.inset(sheet, continuation: end < lines.length),
        continues: continues,
      ));
    }
    return slices;
  }

  static PdfSearchText? _compose(
    List<_PageSlice> rows,
    _Sheet sheet, {
    ({Canvas canvas, FormulaCache formulas})? drawing,
  }) {
    final canvas = drawing?.canvas;
    final text = drawing == null ? StringBuffer() : null;
    final boxes = drawing == null ? <Rect>[] : null;
    var y = sheet.verticalMargin;
    void fill(
      double left,
      double top,
      double width,
      double height,
      Color color,
    ) {
      canvas?.drawRect(
        Rect.fromLTWH(left, top, width, height),
        Paint()..color = color,
      );
    }

    for (final (:row, :lines, :before, :after, :continues) in rows) {
      final h = lines.fold<double>(before + after, (v, l) => v + l.height);
      final left = sheet.margin + row.leftIndent(sheet);
      if (row.band case final band?) {
        final inset = math.min(band.indent, sheet.width * .65);
        // The frame clip owns the page edge. Don't blend it a second time
        // when a quote spans sheets at a fractional device-pixel scale.
        final top = y == 0 ? -1.0 : y;
        final bottom = continues ? sheet.size.height + 1 : y + h;
        fill(
          sheet.margin + inset,
          top,
          sheet.width - inset,
          bottom - top,
          band.tint,
        );
        fill(sheet.margin + inset, top, 2, bottom - top, band.accent);
      } else if (row.header || row.code || row.quote) {
        fill(left, y, sheet.width - row.leftIndent(sheet), h, _tint);
        if (row.quote) fill(left, y, 2, h, _accent);
      }
      if (row.rule) {
        fill(left, y + 3, sheet.width - row.leftIndent(sheet), 1, _rule);
      }
      if (row.table) {
        final pen = Paint()
          ..color = _rule
          ..style = PaintingStyle.stroke
          ..strokeWidth = .65;
        for (var c = 0; c < row.cells.length; c++) {
          canvas?.drawRect(
            Rect.fromLTWH(
              left + c * row.cellWidth(sheet),
              y,
              row.cellWidth(sheet),
              h,
            ),
            pen,
          );
        }
      }
      y += before;
      for (final line in lines) {
        final baseline = y + line.above;
        // Decoration must not rewrap a saved title or change search offsets.
        var titleInset = 0.0;
        if (row.calloutTitle &&
            line.offsets.first == 0 &&
            line.runs.isNotEmpty) {
          final end = line.runs.last;
          if (end.x + end.width + 18 <= sheet.width && line.height >= 14) {
            titleInset = 18;
            if (canvas != null) {
              row.band!.paintIcon(
                canvas,
                Offset(
                  sheet.margin + line.runs.first.x + 7,
                  y + line.height / 2,
                ),
              );
            }
          }
        }
        for (final run in line.runs) {
          final x = sheet.margin + run.x + titleInset;
          text?.write(run.text);
          if (row.checked != null &&
              run.x >= sheet.width * .26 &&
              run.text == row.checked.toString()) {
            final box = Rect.fromLTWH(x, baseline - 10, 10, 10);
            if (canvas != null) _paintCheckbox(canvas, box, row.checked!);
            boxes?.addAll(List.filled(run.text.length, box));
          } else if (run.em case final em?) {
            if (drawing != null) {
              drawing.formulas.paint(
                drawing.canvas,
                run.text,
                run.display,
                em,
                Offset(x, baseline),
              );
            }
            boxes?.addAll(
              List.filled(
                run.text.length,
                Rect.fromLTWH(x, y, run.width, line.height),
              ),
            );
          } else {
            final painter = TextPainter(
              text: TextSpan(text: run.text, style: run.style),
              textDirection: TextDirection.ltr,
            )..layout();
            final sx = painter.width > 0 ? run.width / painter.width : 1.0;
            final origin =
                baseline -
                painter.computeDistanceToActualBaseline(
                  TextBaseline.alphabetic,
                );
            final top = sheet.continuous
                ? ui.clampDouble(
                    origin,
                    0.0,
                    math.max(0.0, sheet.height - painter.height),
                  )
                : origin;
            if (canvas != null) {
              canvas.save();
              canvas.translate(x, top);
              canvas.scale(sx, 1);
              painter.paint(canvas, Offset.zero);
              canvas.restore();
            }
            if (boxes != null) {
              for (var n = 0; n < run.text.length;) {
                final next = TextPainter.isHighSurrogate(run.text.codeUnitAt(n))
                    ? n + 2
                    : n + 1;
                final box = painter
                    .getBoxesForSelection(
                      TextSelection(baseOffset: n, extentOffset: next),
                    )
                    .firstOrNull;
                final rect = box == null
                    ? Rect.zero
                    : Rect.fromLTRB(
                        x + box.left * sx,
                        top + box.top,
                        x + box.right * sx,
                        top + box.bottom,
                      );
                boxes.addAll(List.filled(next - n, rect));
                n = next;
              }
            }
            painter.dispose();
          }
        }
        y += line.height;
      }
      text?.writeln();
      boxes?.add(Rect.zero);
      y += after + row.gap;
    }
    if (boxes == null) return null;
    return PdfSearchText(text: text.toString(), characterBounds: boxes);
  }

  void dispose() {
    _closed = true;
    for (final frame in _frames.values) {
      frame.picture.dispose();
    }
    _frames.clear();
    _sources.clear();
    formulas.dispose();
  }
}
