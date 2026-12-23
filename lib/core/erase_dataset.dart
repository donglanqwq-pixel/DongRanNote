import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui';

import 'geometry.dart';
import 'ink.dart';
import 'models.dart';
import 'scribble_eraser.dart';

/// A deliberately separate, opt-in test notebook. No ordinary notebook IDs,
/// titles, images or text objects enter this schema. Handwriting IS content.
class EraseTestBook {
  static const schema = 'dongran.erase-table.v1';
  static const cellSize = Size(360, 260);
  static const maxRows = 20, maxPoints = 100000, maxStrokes = 1000;
  static const maxBytes = 16 * 1024 * 1024;
  EraseTestBook({List<EraseTestRow>? rows}) : rows = rows ?? [EraseTestRow()];
  final List<EraseTestRow> rows;

  /// Callers may reuse coordinate validation only for rows they have not
  /// mutated since a successful full validation. Counts are always recomputed.
  void validate({Set<EraseTestRow> unchangedRows = const {}}) {
    if (rows.isEmpty || rows.length > maxRows) {
      throw const FormatException('测试本最多 20 行。');
    }
    var points = 0, strokes = 0;
    for (final row in rows) {
      strokes += row.original.length;
      for (final object in [...row.expected, ...?row.actual]) {
        points += object.points.length;
        if (object.type != ObjectType.ink) {
          throw const FormatException('测试本只接收手写笔迹。');
        }
      }
      points += row.original.fold<int>(0, (n, o) => n + o.points.length);
      for (final a in [...row.traces, ...row.expectedEdits]) {
        points += a.points.length;
        if (a.points.isEmpty ||
            (!unchangedRows.contains(row) &&
                a.points.any(
                  (p) =>
                      !p.x.isFinite ||
                      !p.y.isFinite ||
                      p.x < 0 ||
                      p.y < 0 ||
                      p.x > cellSize.width ||
                      p.y > cellSize.height,
                ))) {
          throw const FormatException('轨迹坐标无效。');
        }
      }
      if (row.original.any((o) => o.type != ObjectType.ink)) {
        throw const FormatException('测试本只接收手写笔迹。');
      }
    }
    if (points > maxPoints || strokes > maxStrokes) {
      throw const FormatException('测试本已达上限，请导出后使用新测试本。');
    }
  }

  /// Cheap structural snapshot: stroke geometry is immutable and shared.
  EraseTestBook snapshot() =>
      EraseTestBook(rows: rows.map((row) => row.snapshot()).toList());

  Map<String, dynamic> toJson({bool lazyPoints = false}) => {
    'schema': schema,
    'coordinates': 'cell-local document units; independent of scroll/zoom',
    'cellWidth': cellSize.width,
    'cellHeight': cellSize.height,
    'privacy': 'Contains handwritten vector content. Manual export only.',
    'rows': [
      for (var i = 0; i < rows.length; i++)
        rows[i].toJson(i, lazyPoints: lazyPoints),
    ],
  };

  Uint8List bytes() {
    validate();
    final result = Uint8List.fromList(utf8.encode(jsonEncode(toJson())));
    if (result.length > maxBytes) throw const FormatException('测试本文件过大。');
    return result;
  }

  /// Serialize a detached snapshot in short batches. On web this yields to
  /// input; it is not a worker thread. Never reads the live book after a yield.
  Future<Uint8List> bytesCooperatively({
    Future<void> Function()? yieldControl,
  }) async {
    final detached = snapshot();
    detached.validate();
    final bytes = BytesBuilder(copy: false);
    final buffer = StringBuffer();
    final watch = Stopwatch()..start();
    var work = 0;
    void flush() {
      if (buffer.isEmpty) return;
      bytes.add(utf8.encode(buffer.toString()));
      buffer.clear();
      if (bytes.length > maxBytes) {
        throw const FormatException('测试本文件过大。');
      }
    }

    for (final token in _jsonTokens(detached.toJson(lazyPoints: true))) {
      buffer.write(token);
      if (++work >= 2048 ||
          (work % 64 == 0 && watch.elapsedMicroseconds >= 4000)) {
        flush();
        work = 0;
        await (yieldControl?.call() ?? Future<void>.delayed(Duration.zero));
        watch.reset();
      }
    }
    flush();
    return bytes.takeBytes();
  }

  factory EraseTestBook.fromBytes(Uint8List bytes) {
    if (bytes.length > maxBytes) throw const FormatException('测试本文件过大。');
    final j = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    if (j['schema'] != schema ||
        j['cellWidth'] != cellSize.width ||
        j['cellHeight'] != cellSize.height) {
      throw const FormatException('测试本格式不受支持。');
    }
    final raw = j['rows'] as List;
    if (raw.length > maxRows) throw const FormatException('测试本行数过多。');
    final book = EraseTestBook(
      rows: raw
          .map(
            (r) => EraseTestRow.fromJson(Map<String, dynamic>.from(r as Map)),
          )
          .toList(),
    );
    book.validate();
    return book;
  }
}

enum EraseTestMode { raw, scribble, partial, whole, lasso }

class EraseTestAction {
  EraseTestAction({
    required List<InkPoint> points,
    required this.mode,
    this.radius = 9,
    this.brush = const BrushPreset(),
    this.elapsedMicros = 0,
  }) : points = List<InkPoint>.unmodifiable(points);
  final List<InkPoint> points;
  final EraseTestMode mode;
  final double radius;
  final BrushPreset brush;
  final int elapsedMicros;
  Map<String, dynamic> toJson({bool lazyPoints = false}) => {
    'points': lazyPoints
        ? points.map((p) => p.toJson())
        : points.map((p) => p.toJson()).toList(),
    'mode': mode.name,
    'radius': radius,
    'brush': brush.toJson(),
    'elapsedMicros': elapsedMicros,
  };
  factory EraseTestAction.fromJson(Map<String, dynamic> j) {
    final radius = (j['radius'] as num).toDouble();
    final values = j['points'] as List;
    if (values.length > EraseTestBook.maxPoints ||
        !radius.isFinite ||
        radius <= 0 ||
        radius > 200) {
      throw const FormatException('删除轨迹无效。');
    }
    return EraseTestAction(
      points: values.map(InkPoint.fromJson).toList(),
      mode: EraseTestMode.values.byName(j['mode'] as String),
      radius: radius,
      brush: BrushPreset.fromJson(Map<String, dynamic>.from(j['brush'] as Map)),
      elapsedMicros: j['elapsedMicros'] as int? ?? 0,
    );
  }
}

List<NoteObject> applyEraseTestAction(
  List<NoteObject> original,
  EraseTestAction a,
) {
  if (a.mode == EraseTestMode.raw) {
    throw StateError('原始轨迹待识别，不能假定删除方式。');
  }
  final path = a.points.map((p) => p.offset).toList();
  if (a.mode == EraseTestMode.lasso) {
    if (path.length < 3) return original;
    return original
        .where(
          (o) => !o.locked && objectIntersectsLasso(o, path) ? false : true,
        )
        .toList();
  }
  if (a.mode == EraseTestMode.scribble) {
    return eraseScribbleInk(original, path).objects;
  }
  return eraseInkObjects(
    original,
    path,
    radius: a.radius,
    wholeStroke: a.mode == EraseTestMode.whole,
  ).objects;
}

Map<String, dynamic> _inkJson(NoteObject o, {bool lazyPoints = false}) {
  final j =
      (lazyPoints
              ? o.copyWith(points: const [], inkCompacted: o.inkCompacted)
              : o)
          .toJson();
  if (lazyPoints) j['points'] = o.points.map((p) => p.toJson());
  for (final key in [
    'text',
    'fontSize',
    'fontFamily',
    'bold',
    'textAlign',
    'shape',
    'fillColor',
    'assetId',
    'crop',
    'groupId',
  ]) {
    j.remove(key);
  }
  return j;
}

class EraseTestRow {
  EraseTestRow({
    List<NoteObject>? original,
    List<EraseTestAction>? traces,
    List<EraseTestAction>? expectedEdits,
    this.confirmed = false,
  }) : original = original ?? [],
       traces = traces ?? [],
       expectedEdits = expectedEdits ?? [];
  final List<NoteObject> original;
  final List<EraseTestAction> traces, expectedEdits;
  bool confirmed;
  List<NoteObject>? actual;
  List<NoteObject>? _expected;
  final _expectedHistory = <List<NoteObject>>[];
  bool get canUndoExpected => _expectedHistory.isNotEmpty;
  int? actualMicros;
  bool get originalLocked =>
      traces.isNotEmpty || expectedEdits.isNotEmpty || confirmed;
  List<NoteObject> get expected => _expected ?? original;
  EraseTestRow copyOriginalTemplate() =>
      EraseTestRow(original: List<NoteObject>.of(original));

  EraseTestRow snapshot() {
    final copy = EraseTestRow(
      original: List<NoteObject>.of(original),
      traces: List<EraseTestAction>.of(traces),
      expectedEdits: List<EraseTestAction>.of(expectedEdits),
      confirmed: confirmed,
    );
    copy._expected = _expected == null ? null : List<NoteObject>.of(_expected!);
    copy.actual = actual == null ? null : List<NoteObject>.of(actual!);
    copy.actualMicros = actualMicros;
    copy._expectedHistory.addAll(
      _expectedHistory.map((objects) => List<NoteObject>.of(objects)),
    );
    return copy;
  }

  /// Restore mutable row state without changing the identity used by live
  /// cells and session deletion records. Geometry remains immutable/shared.
  void restoreFrom(EraseTestRow saved) {
    original
      ..clear()
      ..addAll(saved.original);
    traces
      ..clear()
      ..addAll(saved.traces);
    expectedEdits
      ..clear()
      ..addAll(saved.expectedEdits);
    confirmed = saved.confirmed;
    actual = saved.actual == null ? null : List<NoteObject>.of(saved.actual!);
    actualMicros = saved.actualMicros;
    _expected = saved._expected == null
        ? null
        : List<NoteObject>.of(saved._expected!);
    _expectedHistory
      ..clear()
      ..addAll(
        saved._expectedHistory.map((objects) => List<NoteObject>.of(objects)),
      );
  }

  void undoExpected() {
    if (_expectedHistory.isEmpty) return;
    _expected = _expectedHistory.removeLast();
    expectedEdits.removeLast();
    if (expectedEdits.isEmpty) _expected = null;
    confirmed = false;
  }

  void undoOriginal() {
    if (originalLocked || original.isEmpty) return;
    original.removeLast();
    actual = null;
  }

  void undoTrace() {
    if (traces.isEmpty) return;
    traces.removeLast();
    actual = null;
    actualMicros = null;
    confirmed = false;
  }

  void addOriginal(List<InkPoint> points, BrushPreset brush) {
    if (originalLocked) throw StateError('原迹已锁定，避免覆盖标注。');
    if (points.isEmpty) return;
    original.add(createInkStroke(points, brush));
    _expected = null;
    actual = null;
  }

  void addTrace(EraseTestAction trace) {
    if (original.isEmpty) throw StateError('请先在左格写下原迹。');
    traces.add(trace);
    actual = null;
    actualMicros = null;
    confirmed = false;
  }

  void addExpectedEdit(EraseTestAction edit) {
    if (original.isEmpty) throw StateError('请先在左格写下原迹。');
    _expectedHistory.add(List<NoteObject>.of(expected));
    _expected = applyEraseTestAction(expected, edit);
    expectedEdits.add(edit);
    confirmed = false;
  }

  void run() {
    final clock = Stopwatch()..start();
    var objects = List<NoteObject>.of(original);
    for (final trace in traces) {
      objects = applyEraseTestAction(objects, trace);
    }
    clock.stop();
    actual = objects;
    actualMicros = clock.elapsedMicroseconds;
  }

  Map<String, dynamic> toJson(int row, {bool lazyPoints = false}) => {
    'row': row,
    'original': original
        .map((o) => _inkJson(o, lazyPoints: lazyPoints))
        .toList(),
    'deletionTraces': traces
        .map((a) => a.toJson(lazyPoints: lazyPoints))
        .toList(),
    'expected': {
      'source': 'user_edited_third_cell',
      'confirmed': confirmed,
      'status': expectedEdits.isEmpty ? 'unchanged' : 'user_edited',
      'savePolicy': 'automatic_on_each_stroke',
      'edits': expectedEdits
          .map((a) => a.toJson(lazyPoints: lazyPoints))
          .toList(),
      'remaining': expected
          .map((o) => _inkJson(o, lazyPoints: lazyPoints))
          .toList(),
    },
    'actual': actual == null
        ? null
        : {
            'engine': 'geometry_only; scribble recognition not evaluated',
            'remaining': actual!
                .map((o) => _inkJson(o, lazyPoints: lazyPoints))
                .toList(),
            'computeMicros': actualMicros,
          },
  };
  factory EraseTestRow.fromJson(Map<String, dynamic> j) {
    final raw = j['original'] as List;
    if (raw.length > EraseTestBook.maxStrokes) {
      throw const FormatException('笔画过多。');
    }
    final expected = Map<String, dynamic>.from(j['expected'] as Map);
    final row = EraseTestRow(
      original: raw
          .map((o) => NoteObject.fromJson(Map<String, dynamic>.from(o as Map)))
          .toList(),
      traces: (j['deletionTraces'] as List)
          .map(
            (a) =>
                EraseTestAction.fromJson(Map<String, dynamic>.from(a as Map)),
          )
          .toList(),
      expectedEdits: (expected['edits'] as List)
          .map(
            (a) =>
                EraseTestAction.fromJson(Map<String, dynamic>.from(a as Map)),
          )
          .toList(),
      confirmed: expected['confirmed'] == true,
    );
    row._expected = (expected['remaining'] as List)
        .map((o) => NoteObject.fromJson(Map<String, dynamic>.from(o as Map)))
        .toList();
    if (j['actual'] is Map) {
      final actual = j['actual'] as Map;
      row.actual = (actual['remaining'] as List)
          .map((o) => NoteObject.fromJson(Map<String, dynamic>.from(o as Map)))
          .toList();
      row.actualMicros = actual['computeMicros'] as int?;
    }
    return row;
  }
}

/// Streaming JSON tokens keep large sample arrays out of temporary maps/lists.
Iterable<String> _jsonTokens(Object? value) sync* {
  if (value is Map<String, dynamic>) {
    yield '{';
    var first = true;
    for (final entry in value.entries) {
      if (!first) yield ',';
      first = false;
      yield jsonEncode(entry.key);
      yield ':';
      yield* _jsonTokens(entry.value);
    }
    yield '}';
  } else if (value is Iterable) {
    yield '[';
    var first = true;
    for (final item in value) {
      if (!first) yield ',';
      first = false;
      yield* _jsonTokens(item);
    }
    yield ']';
  } else {
    yield jsonEncode(value);
  }
}
