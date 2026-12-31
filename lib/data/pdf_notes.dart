import 'dart:typed_data';

import 'package:pdfcore/pdfcore.dart';

import '../core/ink.dart';
import '../core/models.dart';
import '../core/paper_space.dart';

/// A transient rendering source, never an attachment or a shareable file.
/// The original PDF remains the only source for restoring the annotations.
typedef PdfNotes = ({Uint8List? clean, Set<int> pages});

const _annotations = {
  'Ink',
  'Highlight',
  'Underline',
  'StrikeOut',
  'Squiggly',
  'Text',
  'FreeText',
  'Caret',
  'Line',
  'Square',
  'Circle',
  'Polygon',
  'PolyLine',
};

bool _noteName(String name) => const {
  'note',
  'notes',
  'ink',
  'handwriting',
  'annotations',
  '笔记',
  '笔迹',
  '手写',
  '批注',
}.contains(name.trim().toLowerCase());

extension on PdfDocument {
  PdfValue? value(PdfValue? input) => input == null ? null : resolve(input);

  PdfDictionary? dict(PdfValue? input) => switch (value(input)) {
    final PdfDictionary d => d,
    _ => null,
  };

  List<PdfValue> array(PdfValue? input) => switch (value(input)) {
    PdfArray(:final values) => values,
    _ => const [],
  };
}

/// Only inspect page programs that actually reference a candidate overlay.
/// Never infer ink from colour, geometry or the order of arbitrary images.
Uint8List? _withoutOverlay(PdfDocument doc, PdfPage page) {
  final resources = doc.dict(page.inherited['Resources']);
  final objects = doc.dict(resources?['XObject']);
  final properties = doc.dict(resources?['Properties']);
  final overlays = <String>{};
  for (final name in objects?.values.keys ?? const <String>[]) {
    if (!_noteName(name)) continue;
    final entry = doc.value(objects![name]);
    if (entry is! PdfStream) continue;
    final type = entry.dictionary.name('Subtype');
    if (type == 'Form') {
      final content = doc.decodeStream(entry);
      if (content.length < 64 &&
          PdfContent.decode(content)
              .every((op) => op.operator == 'q' || op.operator == 'Q')) {
        continue;
      }
    } else if (type != 'Image') {
      continue;
    }
    overlays.add(name);
  }
  final groups = <String>{};
  for (final entry
      in properties?.values.entries ?? const <MapEntry<String, PdfValue>>[]) {
    final layer = doc.dict(entry.value);
    if (layer?.name('Type') != 'OCG') continue;
    final name = doc.value(layer!['Name']);
    if (name is PdfString && _noteName(name.text)) groups.add(entry.key);
  }
  if (overlays.isEmpty && groups.isEmpty) return null;

  final program = PdfContent.decode(doc.pageContent(page));
  final kept = <PdfOperation>[];
  var depth = 0;
  for (final op in program) {
    if (depth > 0) {
      if (op.operator == 'BDC' || op.operator == 'BMC') depth++;
      if (op.operator == 'EMC') depth--;
      continue;
    }
    if (op.operands case [PdfName(value: 'OC'), PdfName(:final value)]
        when op.operator == 'BDC' && groups.contains(value)) {
      depth = 1;
      continue;
    }
    if (op.operands case [PdfName(:final value)]
        when op.operator == 'Do' && overlays.contains(value)) {
      continue;
    }
    kept.add(op);
  }
  if (depth != 0 || kept.length == program.length) return null;
  // A standalone drawing named "Ink" might be the entire document.
  const body = {'Do', 'Tj', 'TJ', 'BI', 'S', 's', 'f', 'f*', 'B', 'B*'};
  return kept.any((op) => body.contains(op.operator))
      ? PdfContent.encode(kept)
      : null;
}

PdfNotes separatePdfNotes(Uint8List bytes) {
  const codec = PdfCodec(limits: PdfLimits(maxPages: 2000));
  final doc = codec.decode(bytes);
  final objects = Map.of(doc.objects);
  var lastId = objects.keys.fold(
    0,
    (id, ref) => ref.objectNumber > id ? ref.objectNumber : id,
  );
  final changed = <int>{};
  for (final (index, page) in doc.pages.indexed) {
    final ref = page.reference;
    if (ref == null) continue;
    final edits = <String, PdfValue>{};
    final annotations = doc.array(page.dictionary['Annots']);
    final kept = annotations
        .where((a) => !_annotations.contains(doc.dict(a)?.name('Subtype')))
        .toList();
    if (kept.length != annotations.length) {
      edits['Annots'] = PdfArray(values: kept);
    }
    try {
      final content = _withoutOverlay(doc, page);
      if (content != null) {
        // Do not mutate a content stream shared with another page.
        final stream = PdfReference(objectNumber: ++lastId);
        objects[stream] = PdfStreams.encode(bytes: content, compress: false);
        edits['Contents'] = stream;
      }
    } on FormatException {
      // An opaque page program does not prevent filtering standard annotations.
    }
    if (edits.isEmpty) continue;
    objects[ref] = page.dictionary.copyWith(values: edits);
    changed.add(index);
  }
  return (
    clean: changed.isEmpty
        ? null
        : codec.encode(doc.copyWith(objects: objects)),
    pages: changed,
  );
}

/// Copy standard InkList polylines, not an approximation of bitmap strokes.
/// Import only whole ink layers: otherwise hiding the original would also
/// conceal, for example, a highlight the user never asked to convert.
List<NoteObject> extractPdfInk((Uint8List, NotePage) input) {
  final (bytes, page) = input;
  final doc = const PdfCodec(limits: PdfLimits(maxPages: 2000)).decode(bytes);
  final bg = page.background;
  final source = doc.pages[bg.sourcePage];
  final box = doc.array(
    source.inherited['CropBox'] ?? source.inherited['MediaBox'],
  );
  if (box.length != 4 ||
      (source.inherited.integer('Rotate') ?? 0) != 0 ||
      _withoutOverlay(doc, source) != null) {
    return [];
  }
  double number(PdfValue v) => (doc.resolve(v) as PdfNumber).value.toDouble();
  final [left, bottom, right, top] = box.map(number).toList();
  if (right <= left || top <= bottom) return [];
  final sx = page.width / (right - left) / bg.crop.width;
  final sy = page.sourceHeight / (top - bottom) / bg.crop.height;
  final strokes = <NoteObject>[];
  for (final item in doc.array(source.dictionary['Annots'])) {
    final annot = doc.dict(item);
    final type = annot?.name('Subtype');
    if (!_annotations.contains(type)) continue;
    if (type != 'Ink' || annot == null) return [];
    final color = doc.array(annot['C']).map(number).toList();
    int component(double value) => (value.clamp(0, 1) * 255).round();
    final width = doc.dict(annot['BS'])?['W'];
    final brush = BrushPreset(
      kind: BrushKind.ballpoint,
      width: ((width == null ? 1 : number(width)) * sx).clamp(.1, 150),
      color: color.length == 3
          ? 0xff000000 |
                component(color[0]) << 16 |
                component(color[1]) << 8 |
                component(color[2])
          : 0xff000000,
      pressureEnabled: false,
      speedEnabled: false,
      tiltEnabled: false,
      smoothing: 0,
    );
    final lines = doc.array(annot['InkList']);
    if (lines.isEmpty) return [];
    for (final line in lines) {
      final xy = doc.array(line);
      if (xy.length < 2 || xy.length.isOdd) return [];
      final points = <InkPoint>[];
      for (var i = 0; i < xy.length; i += 2) {
        final x =
            (number(xy[i]) - left) * sx -
            bg.crop.left * page.width / bg.crop.width;
        final y =
            (top - number(xy[i + 1])) * sy -
            bg.crop.top * page.sourceHeight / bg.crop.height;
        if (x < 0 || x > page.width || y < 0 || y > page.sourceHeight) return [];
        points.add(InkPoint(x, page.displayY(y)));
      }
      strokes.add(createInkStroke(points, brush));
    }
  }
  return strokes;
}
