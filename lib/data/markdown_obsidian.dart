part of 'markdown_paper.dart';

// Let Markdown strip the quote markers and parse the body normally. In
// particular, don't treat a marker inside a code fence as a callout.
class _CalloutSyntax extends md.BlockquoteSyntax {
  const _CalloutSyntax();
  static final _marker = RegExp(
    r'^ {0,3}>[ \t]*\[!([\w-]+)(?:\|[^\]]*)?\][+-]?[ \t]*(.*)$',
  );

  @override
  bool canParse(md.BlockParser parser) =>
      _marker.hasMatch(parser.current.content);

  @override
  md.Node parse(md.BlockParser parser) {
    final match = _marker.firstMatch(parser.current.content)!;
    final type = match[1]!.toLowerCase();
    final title = match[2]!.trim();
    final body = parseChildLines(parser)..removeAt(0);
    return md.Element('blockquote', [
      md.Element(
        'callout',
        [md.UnparsedContent(title.isEmpty ? _label(type) : title)],
        {'type': type},
      ),
      ...md.BlockParser(body, parser.document).parseLines(parentSyntax: this),
    ]);
  }

  static String _label(String type) =>
      type[0].toUpperCase() + type.substring(1);
}

class _QuoteBand {
  _QuoteBand(this.indent, this.type);
  final double indent;
  final String? type;
  late final Color accent = switch (type) {
    'success' ||
    'check' ||
    'done' ||
    'tip' ||
    'hint' => const Color(0xff177353),
    'warning' ||
    'caution' ||
    'attention' ||
    'question' ||
    'faq' ||
    'help' => const Color(0xff945410),
    'failure' ||
    'fail' ||
    'missing' ||
    'danger' ||
    'error' ||
    'bug' => const Color(0xffa62f43),
    'example' || 'important' => const Color(0xff6843a2),
    _ => _accent,
  };
  late final Color tint = Color.lerp(const Color(0xffffffff), accent, .08)!;

  void paintIcon(Canvas canvas, Offset center) {
    final icon = switch (type) {
      'success' || 'check' || 'done' => LucideIcons.check,
      'note' => LucideIcons.pencil,
      'abstract' || 'summary' || 'tldr' => LucideIcons.clipboardList,
      'todo' => LucideIcons.circleCheck,
      'tip' || 'hint' || 'important' => LucideIcons.lightbulb,
      'question' || 'help' || 'faq' => LucideIcons.circleQuestionMark,
      'warning' || 'caution' || 'attention' => LucideIcons.triangleAlert,
      'failure' || 'fail' || 'missing' => LucideIcons.x,
      'danger' || 'error' => LucideIcons.flame,
      'bug' => LucideIcons.bug,
      'example' => LucideIcons.list,
      'quote' || 'cite' => LucideIcons.quote,
      _ => LucideIcons.info,
    };
    final painter = TextPainter(
      text: TextSpan(
        text: String.fromCharCode(icon.codePoint),
        style: TextStyle(
          fontFamily: icon.fontFamily,
          package: icon.fontPackage,
          fontSize: 14,
          height: 1,
          color: accent,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    painter.paint(canvas, center - painter.size.center(Offset.zero));
    painter.dispose();
  }
}

// Frontmatter is a read-only part of the original paper. Invalid YAML or a
// leading horizontal rule must not swallow the beginning of the document.
String _readProperties(String source, _Document doc) {
  final match = RegExp(
    r'^---[ \t]*\r?\n([\s\S]*?)^---[ \t]*\r?$',
    multiLine: true,
  ).matchAsPrefix(source);
  if (match == null) return source;
  final Object? properties;
  try {
    properties = loadYaml(match[1]!);
  } on YamlException {
    return source;
  }
  if (properties is! YamlMap || properties.isEmpty) return source;
  final fields = <_Row>[];
  for (final entry in properties.nodes.entries) {
    final key = (entry.key as YamlNode).value;
    final value = entry.value;
    if (key is! String) return source;
    final tags = key == 'tags' || key == 'tag';
    final items = value is YamlList ? value.nodes : [value];
    final spans = <TextSpan>[];
    for (final item in items) {
      if (spans.isNotEmpty) spans.add(TextSpan(text: tags ? '   ' : '、'));
      final label = item is YamlScalar
          ? item.value?.toString() ?? ''
          : item.span.text;
      spans.add(
        TextSpan(
          text: tags ? '  $label  ' : label,
          style: tags
              ? const TextStyle(color: _accent, backgroundColor: _tint)
              : null,
        ),
      );
    }
    fields.add(
      _Row(
        [
          TextSpan(
            text: key,
            style: const TextStyle(color: _accent),
          ),
          TextSpan(children: spans),
        ],
        property: true,
        checked: value.value is bool ? value.value as bool : null,
      )..gap = 0,
    );
  }
  doc.rows.add(_Row([const TextSpan(text: '笔记属性')], header: true));
  doc.rows.addAll(fields);
  doc.rows.add(_Row([], rule: true));
  return source.substring(match.end);
}

void _paintCheckbox(Canvas canvas, Rect box, bool checked) {
  final pen = Paint()
    ..color = _accent
    ..strokeWidth = 1.1
    ..style = PaintingStyle.stroke;
  canvas.drawRRect(RRect.fromRectAndRadius(box, const Radius.circular(2)), pen);
  if (checked) {
    canvas.drawPath(
      Path()
        ..moveTo(box.left + 2, box.top + 5)
        ..relativeLineTo(2, 2)
        ..relativeLineTo(4, -4),
      pen,
    );
  }
}
