import 'dart:ui';

import 'package:pdfrx/pdfrx.dart';

/// Rebuildable PDF text with one paper-local rectangle per UTF-16 code unit.
/// Cropped-out characters keep their offsets and have [Rect.zero] bounds.
class PdfSearchText {
  PdfSearchText({required this.text, required List<Rect> characterBounds})
    : characterBounds = List.unmodifiable(characterBounds) {
    if (text.length != characterBounds.length) {
      throw const FormatException('PDF 文字与字符坐标数量不一致');
    }
  }

  final String text;
  final List<Rect> characterBounds;

  Map<String, dynamic> toJson() => {
    'text': text,
    'characterBounds': [
      for (final rect in characterBounds)
        [rect.left, rect.top, rect.width, rect.height],
    ],
  };

  factory PdfSearchText.fromJson(Map<String, dynamic> json) {
    final bounds = <Rect>[];
    for (final value in json['characterBounds'] as List) {
      final coordinates = value as List;
      if (coordinates.length != 4 ||
          coordinates.any((v) => v is! num || !v.isFinite)) {
        throw const FormatException('PDF 字符坐标无效');
      }
      final rect = Rect.fromLTWH(
        (coordinates[0] as num).toDouble(),
        (coordinates[1] as num).toDouble(),
        (coordinates[2] as num).toDouble(),
        (coordinates[3] as num).toDouble(),
      );
      if (rect.width < 0 || rect.height < 0) {
        throw const FormatException('PDF 字符坐标无效');
      }
      bounds.add(rect);
    }
    return PdfSearchText(text: json['text'] as String, characterBounds: bounds);
  }
}

/// Maps pdfrx's rotated, top-left page rectangle through the same independent
/// X/Y crop scaling used by the paper painter. Invisible glyphs stay empty.
Rect pdfSearchRectToPaper(
  Rect sourceRect, {
  required Size sourceSize,
  required Rect crop,
  required Size paperSize,
}) {
  if (sourceRect.isEmpty) return Rect.zero;
  final mapped = Rect.fromLTRB(
    (sourceRect.left / sourceSize.width - crop.left) /
        crop.width *
        paperSize.width,
    (sourceRect.top / sourceSize.height - crop.top) /
        crop.height *
        paperSize.height,
    (sourceRect.right / sourceSize.width - crop.left) /
        crop.width *
        paperSize.width,
    (sourceRect.bottom / sourceSize.height - crop.top) /
        crop.height *
        paperSize.height,
  ).intersect(Offset.zero & paperSize);
  return mapped.isEmpty ? Rect.zero : mapped;
}

/// Native PDFium emits a rectangle per Unicode scalar; browser backends may
/// already emit one per UTF-16 unit. Preserve String match offsets in both cases.
List<Rect> pdfCharacterBoundsUtf16(String text, List<Rect> bounds) {
  if (bounds.length == text.length) return List.unmodifiable(bounds);
  final scalars = text.runes.toList();
  if (bounds.length != scalars.length) {
    throw const FormatException('PDF 文字与字符坐标数量不一致');
  }
  return List.unmodifiable([
    for (var i = 0; i < scalars.length; i++) ...[
      bounds[i],
      if (scalars[i] > 0xffff) bounds[i],
    ],
  ]);
}

PdfSearchText pdfSearchTextForPage({
  required PdfPageRawText sourceText,
  required PdfPage sourcePage,
  required Rect crop,
  required Size paperSize,
}) => PdfSearchText(
  text: sourceText.fullText,
  characterBounds: pdfCharacterBoundsUtf16(sourceText.fullText, [
    for (final rect in sourceText.charRects)
      pdfSearchRectToPaper(
        rect.toRect(page: sourcePage),
        sourceSize: Size(sourcePage.width, sourcePage.height),
        crop: crop,
        paperSize: paperSize,
      ),
  ]),
);
