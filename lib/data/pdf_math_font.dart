import 'dart:typed_data';

part 'pdf_mobile_font.dart';

// PDFium selects one face for the entire substitute CID font, even when a
// run mixes Chinese and maths. Give it one static TrueType face with the
// missing symbols. Inputs are system fonts only, never bytes from a PDF.
Uint8List? withMathSymbols(Uint8List chinese, Uint8List symbols) {
  final base = _tables(chinese);
  final donor = _tables(symbols);
  if (base == null || donor == null) return null;
  final count = base['maxp']!.getUint16(4);
  final em = base['head']!.getUint16(18);
  final scale = em / donor['head']!.getUint16(18);
  if (scale <= 0 || scale >= 2 || base['hhea']!.getUint16(34) != count) {
    return null;
  }
  final groups = _unicodeGroups(base['cmap']!);
  final extra = _unicodeGroups(donor['cmap']!);
  if (groups.isEmpty || extra.isEmpty) return null;
  final outlines = BytesBuilder(copy: false);
  final offsets = BytesBuilder(copy: false);
  final metrics = BytesBuilder(copy: false);
  final end = base['loca']!.getUint32(count * 4);
  var next = count;
  void append(ByteData glyph, int advance, int bearing) {
    outlines.add(Uint8List.sublistView(glyph));
    if (outlines.length.isOdd) outlines.addByte(0);
    offsets.add(
      (ByteData(4)..setUint32(0, end + outlines.length)).buffer.asUint8List(),
    );
    metrics.add(
      (ByteData(4)
            ..setUint16(0, advance)
            ..setInt16(2, bearing))
          .buffer
          .asUint8List(),
    );
    next++;
  }

  final missing = <_Group>[];
  var i = 0;
  for (final range in extra) {
    if (range.last < 0x2070 || range.first > 0x22ff) continue;
    for (var c = range.first; c <= range.last && c <= 0x22ff; c++) {
      // Super/subscripts, letterlike symbols, arrows and mathematical operators.
      if (c < 0x2070 || (c > 0x209f && c < 0x2100)) continue;
      while (i < groups.length && groups[i].last < c) {
        i++;
      }
      if (i < groups.length && groups[i].first <= c) continue;
      final id = range.glyph + c - range.first;
      if (id == 0 || id >= donor['hhea']!.getUint16(34)) continue;
      final loca = donor['loca']!;
      final start = loca.getUint32(id * 4);
      final stop = loca.getUint32(id * 4 + 4);
      if (stop <= start) continue;
      final raw = ByteData.sublistView(donor['glyf']!, start, stop);
      final contours = raw.getInt16(0);
      // Compound glyphs depend on donor-specific indices. Only copy standalone
      // outlines and strip instructions that refer to the donor's hint program.
      if (contours <= 0) continue;
      final points = raw.getUint16(10 + (contours - 1) * 2) + 1;
      final maxp = base['maxp']!;
      // Both the standalone outline and its wrapper need space in the
      // rasterizer, including when the original face had no composites.
      for (final (offset, value) in [
        (6, points),
        (8, contours),
        (10, points),
        (12, contours),
        (28, 1),
        (30, 1),
      ]) {
        if (maxp.getUint16(offset) < value) maxp.setUint16(offset, value);
      }
      final instructions = 10 + contours * 2;
      final skip = raw.getUint16(instructions);
      final simple = ByteData(raw.lengthInBytes - skip);
      final bytes = Uint8List.sublistView(simple);
      bytes.setRange(0, instructions, Uint8List.sublistView(raw));
      bytes.setRange(
        instructions + 2,
        bytes.length,
        Uint8List.sublistView(raw),
        instructions + 2 + skip,
      );
      final width = donor['hmtx']!.getUint16(id * 4);
      final bearing = donor['hmtx']!.getInt16(id * 4 + 2);
      append(simple, width, bearing);
      // TrueType composite with a single, uniformly scaled component. The
      // original CID spacing is still determined by the PDF's W/DW entries.
      final scaled = ByteData(20)
        ..setInt16(0, -1)
        ..setUint16(10, 0x000b)
        ..setUint16(12, next - 1)
        ..setInt16(18, (scale * 16384).round());
      for (var j = 2; j <= 8; j += 2) {
        scaled.setInt16(j, (raw.getInt16(j) * scale).round());
      }
      missing.add((first: c, last: c, glyph: next));
      append(scaled, (width * scale).round(), (bearing * scale).round());
    }
  }
  if (missing.isEmpty || next > 0xffff) return null;
  groups.addAll(missing);
  // Keep default outlines, not variation tables indexed by the old glyph count.
  return _staticFace({
    'OS/2': [base['OS/2']!],
    'cmap': [_unicodeCmap(groups)],
    'glyf': [
      ByteData.sublistView(base['glyf']!, 0, end),
      ByteData.sublistView(outlines.takeBytes()),
    ],
    'head': [base['head']!..setUint32(8, 0)],
    'hhea': [base['hhea']!..setUint16(34, next)],
    'hmtx': [base['hmtx']!, ByteData.sublistView(metrics.takeBytes())],
    'loca': [base['loca']!, ByteData.sublistView(offsets.takeBytes())],
    'maxp': [base['maxp']!..setUint16(4, next)],
    'name': [base['name']!],
    'post': [ByteData.sublistView(base['post']!, 0, 32)..setUint32(0, 0x30000)],
  });
}

Map<String, ByteData>? _tables(Uint8List source) {
  final file = ByteData.sublistView(source);
  if (file.getUint32(0) != 0x10000) return null;
  final tables = <String, ByteData>{};
  for (var i = 0; i < file.getUint16(4); i++) {
    final pos = 12 + 16 * i;
    final start = file.getUint32(pos + 8);
    final tag = String.fromCharCodes(source, pos, pos + 4);
    tables[tag] = ByteData.sublistView(
      source,
      start,
      start + file.getUint32(pos + 12),
    );
  }
  const required = [
    'OS/2',
    'cmap',
    'glyf',
    'head',
    'hhea',
    'hmtx',
    'loca',
    'maxp',
    'name',
    'post',
  ];
  if (!required.every(tables.containsKey) ||
      tables['head']!.getInt16(50) != 1) {
    return null;
  }
  return tables;
}

typedef _Group = ({int first, int last, int glyph});

ByteData _unicodeCmap(List<_Group> groups) {
  groups.sort((a, b) => a.first.compareTo(b.first));
  final cmap = ByteData(28 + groups.length * 12)
    ..setUint16(2, 1)
    ..setUint16(4, 3)
    ..setUint16(6, 10)
    ..setUint32(8, 12)
    ..setUint16(12, 12)
    ..setUint32(16, 16 + groups.length * 12)
    ..setUint32(24, groups.length);
  for (final (index, group) in groups.indexed) {
    final pos = 28 + index * 12;
    cmap.setUint32(pos, group.first);
    cmap.setUint32(pos + 4, group.last);
    cmap.setUint32(pos + 8, group.glyph);
  }
  return cmap;
}

List<_Group> _unicodeGroups(ByteData cmap) {
  for (var i = 0; i < cmap.getUint16(2); i++) {
    final offset = cmap.getUint32(8 + i * 8);
    if (cmap.getUint16(offset) != 12) continue;
    return List.generate(cmap.getUint32(offset + 12), (index) {
      final p = offset + 16 + index * 12;
      return (
        first: cmap.getUint32(p),
        last: cmap.getUint32(p + 4),
        glyph: cmap.getUint32(p + 8),
      );
    });
  }
  return [];
}

Uint8List _staticFace(Map<String, List<ByteData>> tables) {
  final size = tables.length;
  var pos = 12 + size * 16;
  final lengths = tables.values
      .map((parts) => parts.fold(0, (n, part) => n + part.lengthInBytes))
      .toList();
  final file = ByteData(
    lengths.fold(pos, (n, length) => n + ((length + 3) & ~3)),
  );
  final bytes = Uint8List.sublistView(file);
  final search = 16 << (size.bitLength - 1);
  final cubic = tables.containsKey('CFF ') || tables.containsKey('CFF2');
  file.setUint32(0, cubic ? 0x4f54544f : 0x10000);
  file.setUint16(4, size);
  file.setUint16(6, search);
  file.setUint16(8, size.bitLength - 1);
  file.setUint16(10, 16 * size - search);
  var head = 0;
  var sum = 0;
  for (final (i, entry) in tables.entries.indexed) {
    final dir = 12 + i * 16;
    if (entry.key == 'head') head = pos;
    bytes.setRange(dir, dir + 4, entry.key.codeUnits);
    file.setUint32(dir + 8, pos);
    file.setUint32(dir + 12, lengths[i]);
    final start = pos;
    for (final part in entry.value) {
      bytes.setRange(
        pos,
        pos + part.lengthInBytes,
        Uint8List.sublistView(part),
      );
      pos += part.lengthInBytes;
    }
    pos = (pos + 3) & ~3;
    var checksum = 0;
    for (var p = start; p < pos; p += 4) {
      checksum += file.getUint32(p);
    }
    file.setUint32(dir + 4, checksum);
    sum += checksum;
  }
  for (var p = 0; p < 12 + size * 16; p += 4) {
    sum += file.getUint32(p);
  }
  file.setUint32(head + 8, 0xb1b0afba - sum);
  return bytes;
}
