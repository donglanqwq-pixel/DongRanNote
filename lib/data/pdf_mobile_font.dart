part of 'pdf_math_font.dart';

// pdfrx reads the first face of a collection. Android's Noto CJK normally
// puts Japanese first. Select by PostScript name, never by collection index.
Map<String, Uint8List> pdfChineseTables(Uint8List bytes) {
  final file = ByteData.sublistView(bytes);
  final collection = file.getUint32(0) == 0x74746366;
  final count = collection ? file.getUint32(8) : 1;
  Map<String, Uint8List>? first;
  for (var i = 0; i < count; i++) {
    final face = collection ? file.getUint32(12 + i * 4) : 0;
    final tables = <String, Uint8List>{};
    for (var t = 0; t < file.getUint16(face + 4); t++) {
      final pos = face + 12 + t * 16;
      final start = file.getUint32(pos + 8);
      final tag = String.fromCharCodes(bytes, pos, pos + 4);
      tables[tag] = Uint8List.sublistView(
        bytes,
        start,
        start + file.getUint32(pos + 12),
      );
    }
    first ??= tables;
    final names = tables['name'];
    if (names != null && _simplifiedChinese(ByteData.sublistView(names))) {
      return tables;
    }
  }
  return first ?? const {};
}

bool _simplifiedChinese(ByteData names) {
  for (var i = 0; i < names.getUint16(2); i++) {
    final p = 6 + i * 12;
    if (names.getUint16(p + 6) != 6) continue;
    final start = names.getUint16(4) + names.getUint16(p + 10);
    final end = start + names.getUint16(p + 8);
    final name = String.fromCharCodes(
      Uint8List.sublistView(names, start, end).where((n) => n != 0),
    ).toLowerCase();
    if (name.contains('cjksc') ||
        name.contains('fangsc') ||
        name.contains('songtisc')) {
      return true;
    }
  }
  return false;
}

// A private copy, never a font loaded from a document or written back to disk.
// Android reads system sfnt tables, iPad supplies them via Core Text.
Uint8List? mobilePdfFace(Map<String, Uint8List> source, Uint8List paths) {
  const required = ['head', 'hhea', 'hmtx', 'maxp', 'cmap', 'name'];
  if (!required.every(source.containsKey)) return null;
  final tables = {
    for (final tag in [
      ...required,
      'OS/2',
      'post',
      'glyf',
      'loca',
      'cvt ',
      'prep',
      'fpgm',
      'gasp',
      'CFF ',
      'CFF2',
      'VORG',
      'vhea',
      'vmtx',
      'fvar',
      'avar',
      'STAT',
      'HVAR',
      'VVAR',
      'gvar',
    ])
      if (source[tag] case final data?) tag: ByteData.sublistView(data),
  };
  final groups = _unicodeGroups(tables['cmap']!);
  if (groups.isEmpty) groups.addAll(_bmpGroups(tables['cmap']!));
  final glyphCount = tables['maxp']!.getUint16(4);
  final em = tables['head']!.getUint16(18);
  final cubic = tables['CFF '] ?? tables['CFF2'];
  if (cubic == null && (tables['glyf'] == null || tables['loca'] == null)) {
    return null;
  }
  if (groups.isNotEmpty && (em == 1000 || (em == 2048 && cubic == null))) {
    final used = Uint8List(glyphCount);
    final present = Uint8List(65536);
    for (final g in groups) {
      used.fillRange(g.glyph, g.glyph + g.last - g.first + 1, 1);
      if (g.first < present.length) {
        present.fillRange(g.first, (g.last + 1).clamp(0, present.length), 1);
      }
    }
    final missing = _missingPaths(paths, present, em, cubic != null);
    if (missing.isNotEmpty) {
      if (cubic != null) {
        _supplementCff(tables, cubic, groups, used, missing);
      } else {
        _supplementGlyf(tables, groups, glyphCount, missing);
      }
    }
  }
  tables['head']!.setUint32(8, 0);
  final tags = tables.keys.toList()..sort();
  return _staticFace({
    for (final tag in tags) tag: [tables[tag]!],
  });
}

// Older system faces use a segmented BMP cmap instead of UCS-4 groups.
List<_Group> _bmpGroups(ByteData cmap) {
  for (var i = 0; i < cmap.getUint16(2); i++) {
    final p = 4 + i * 8;
    final platform = cmap.getUint16(p);
    final start = cmap.getUint32(p + 4);
    if (platform != 0 && (platform != 3 || cmap.getUint16(p + 2) != 1)) {
      continue;
    }
    if (cmap.getUint16(start) != 4) continue;
    final span = cmap.getUint16(start + 6);
    final groups = <_Group>[];
    for (var j = 0; j < span; j += 2) {
      final end = cmap.getUint16(start + 14 + j);
      final first = cmap.getUint16(start + 16 + span + j);
      final delta = cmap.getInt16(start + 16 + 2 * span + j);
      final at = start + 16 + 3 * span + j;
      final offset = cmap.getUint16(at);
      for (var code = first; code <= end && code < 0xffff; code++) {
        final raw = offset == 0
            ? code
            : cmap.getUint16(at + offset + (code - first) * 2);
        if (offset != 0 && raw == 0) continue;
        final id = (raw + delta) & 0xffff;
        if (id == 0) continue;
        if (groups.isNotEmpty &&
            groups.last.last + 1 == code &&
            groups.last.glyph + code - groups.last.first == id) {
          final previous = groups.removeLast();
          groups.add((
            first: previous.first,
            last: code,
            glyph: previous.glyph,
          ));
        } else {
          groups.add((first: code, last: code, glyph: id));
        }
      }
    }
    return groups;
  }
  return [];
}

typedef _SymbolPath = ({int code, int advance, Uint8List outline});

List<_SymbolPath> _missingPaths(
  Uint8List bytes,
  Uint8List present,
  int em,
  bool cubic,
) {
  // Record layout from tool/build_pdf_math_paths.py: code, advance in
  // 2048ths, three lengths, then glyf(1000), Type2(1000), glyf(2048).
  final data = ByteData.sublistView(bytes);
  final result = <_SymbolPath>[];
  for (var pos = 0; pos < bytes.length;) {
    final code = data.getUint16(pos);
    final a = pos + 10;
    final b = a + data.getUint16(pos + 4);
    final c = b + data.getUint16(pos + 6);
    final end = c + data.getUint16(pos + 8);
    if (present[code] == 0) {
      final (start, stop) = cubic
          ? (b, c)
          : em == 1000
          ? (a, b)
          : (c, end);
      result.add((
        code: code,
        advance: (data.getUint16(pos + 2) * em / 2048).round(),
        outline: Uint8List.sublistView(bytes, start, stop),
      ));
    }
    pos = end;
  }
  return result;
}

// Expand compressed horizontal metrics before assigning a new width: the
// last full advance in an hmtx table can be shared by thousands of glyphs.
ByteData _fullMetrics(Map<String, ByteData> tables, int count, int total) {
  final n = tables['hhea']!.getUint16(34);
  final old = tables['hmtx']!;
  final metrics = ByteData(total * 4);
  Uint8List.sublistView(metrics).setRange(0, n * 4, Uint8List.sublistView(old));
  for (var i = n; i < count; i++) {
    metrics.setUint16(i * 4, old.getUint16((n - 1) * 4));
    metrics.setInt16(i * 4 + 2, old.getInt16(n * 4 + (i - n) * 2));
  }
  tables['hhea']!.setUint16(34, total);
  tables['hmtx'] = metrics;
  return metrics;
}

void _supplementGlyf(
  Map<String, ByteData> tables,
  List<_Group> groups,
  int count,
  List<_SymbolPath> missing,
) {
  final total = count + missing.length;
  if (total > 65535) return;
  final short = tables['head']!.getInt16(50) == 0;
  final old = tables['loca']!;
  final offsets = ByteData(4 * (total + 1));
  for (var i = 0; i <= count; i++) {
    offsets.setUint32(
      4 * i,
      short ? old.getUint16(2 * i) * 2 : old.getUint32(4 * i),
    );
  }
  final metrics = _fullMetrics(tables, count, total);
  final data = BytesBuilder(copy: false)
    ..add(
      Uint8List.sublistView(tables['glyf']!, 0, offsets.getUint32(count * 4)),
    );
  final maxp = tables['maxp']!;
  for (final (i, path) in missing.indexed) {
    final id = count + i;
    final raw = ByteData.sublistView(path.outline);
    final contours = raw.getUint16(0);
    final points = raw.getUint16(8 + contours * 2) + 1;
    if (maxp.getUint16(6) < points) maxp.setUint16(6, points);
    if (maxp.getUint16(8) < contours) maxp.setUint16(8, contours);
    metrics.setUint16(id * 4, path.advance);
    metrics.setInt16(id * 4 + 2, raw.getInt16(2));
    data.add(path.outline);
    if (data.length.isOdd) data.addByte(0);
    offsets.setUint32(4 * (id + 1), data.length);
    groups.add((first: path.code, last: path.code, glyph: id));
  }
  maxp.setUint16(4, total);
  tables['head']!.setInt16(50, 1);
  tables['glyf'] = ByteData.sublistView(data.takeBytes());
  tables['loca'] = offsets;
  tables['cmap'] = _unicodeCmap(groups);
  tables['post'] = ByteData(32)..setUint32(0, 0x30000);
  // Use the default static instance. Variation/vertical metrics describe
  // the previous glyph count, not the appended outlines.
  for (final tag in [
    'gvar',
    'fvar',
    'avar',
    'STAT',
    'HVAR',
    'VVAR',
    'vhea',
    'vmtx',
  ]) {
    tables.remove(tag);
  }
}

// CJK collections already use all 65535 glyph IDs. In this rendering-only
// face PDFium maps Unicode directly, without layout features. Reuse only
// unencoded slots and leave the original CID, subroutine and INDEX offsets
// untouched. Prefer the smallest fitting slot to minimise no-op moves.
void _supplementCff(
  Map<String, ByteData> tables,
  ByteData cff,
  List<_Group> groups,
  Uint8List used,
  List<_SymbolPath> missing,
) {
  final v2 = cff.getUint8(0) == 2;
  final index = _charStringsOffset(cff, v2);
  if (index == null) return;
  final count = v2 ? cff.getUint32(index) : cff.getUint16(index);
  if (count != used.length) return;
  final header = index + (v2 ? 4 : 2);
  final size = cff.getUint8(header);
  if (size < 1 || size > 4) return;
  final start = header + (count + 1) * size;
  int offset(int i) {
    var n = 0;
    for (var j = 0; j < size; j++) {
      n = n * 256 + cff.getUint8(header + 1 + i * size + j);
    }
    return start + n;
  }

  final slots = <int, List<int>>{};
  for (var id = 1; id < count; id++) {
    if (used[id] != 0) continue;
    final length = offset(id + 1) - offset(id);
    if (length > 0) (slots[length] ??= []).add(id);
  }
  final lengths = slots.keys.toList()..sort();
  final metrics = _fullMetrics(tables, count, count);
  final bytes = Uint8List.sublistView(cff);
  for (final path in missing) {
    final need = path.outline.length + (v2 ? 0 : 1);
    for (final length in lengths) {
      final room = length - need;
      if (room < 0 || room == 1 || slots[length]!.isEmpty) continue;
      final id = slots[length]!.removeLast();
      final end = offset(id + 1);
      var p = offset(id);
      bytes.setRange(p, p + path.outline.length, path.outline);
      p += path.outline.length;
      // Each zero-distance hmoveto takes two bytes, rmoveto three.
      if (room.isOdd) {
        bytes[p++] = 139;
        bytes[p++] = 139;
        bytes[p++] = 21;
      }
      while (p + 1 < end) {
        bytes[p++] = 139;
        bytes[p++] = 22;
      }
      if (!v2) bytes[p] = 14;
      metrics.setUint16(id * 4, path.advance);
      metrics.setInt16(id * 4 + 2, 0);
      groups.add((first: path.code, last: path.code, glyph: id));
      break;
    }
  }
  tables['cmap'] = _unicodeCmap(groups);
}

// Read only the Top DICT CharStrings operand (operator 17).
int? _charStringsOffset(ByteData data, bool v2) {
  final header = data.getUint8(2);
  int firstOffset(int index) {
    final count = data.getUint16(index);
    final size = data.getUint8(index + 2);
    if (size < 1 || size > 4 || count == 0) {
      throw const FormatException('CFF INDEX');
    }
    return index + 3 + (count + 1) * size;
  }

  var pos = header;
  int end;
  if (v2) {
    end = header + data.getUint16(3);
  } else {
    final name = firstOffset(header);
    if (data.getUint16(header) != 1 || data.getUint8(header + 2) != 1) {
      return null;
    }
    final dict = name + data.getUint8(header + 4) - 1;
    pos = firstOffset(dict);
    final size = data.getUint8(dict + 2);
    var last = 0;
    for (var i = 0; i < size; i++) {
      last = last * 256 + data.getUint8(dict + 3 + size + i);
    }
    end = pos + last - 1;
  }
  int? value;
  while (pos < end) {
    final b = data.getUint8(pos++);
    if (b == 17) return value;
    if (b == 28) {
      value = data.getInt16(pos);
      pos += 2;
    } else if (b == 29) {
      value = data.getInt32(pos);
      pos += 4;
    } else if (b == 30) {
      while (pos < end) {
        final pair = data.getUint8(pos++);
        if (pair & 15 == 15 || pair >> 4 == 15) break;
      }
      value = null;
    } else if (b >= 32 && b <= 246) {
      value = b - 139;
    } else if (b >= 247 && b <= 250) {
      value = (b - 247) * 256 + data.getUint8(pos++) + 108;
    } else if (b >= 251 && b <= 254) {
      value = -(b - 251) * 256 - data.getUint8(pos++) - 108;
    } else {
      if (b == 12) pos++;
      value = null;
    }
  }
  return null;
}
