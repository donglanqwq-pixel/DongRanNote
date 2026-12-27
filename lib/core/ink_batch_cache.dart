import 'dart:math' as math;
import 'dart:ui';

import 'models.dart';

/// Ordered, bounded display-list chunks for immutable ink objects.
/// A page repaint/append need not regenerate every stroke beyond the single
/// stroke cache. Non-ink objects are always drawn live, in their original order.
/// The sample budget is a complexity bound, NOT an exact GPU byte budget.
class InkBatchCache {
  InkBatchCache({
    this.chunkSize = 32,
    this.maxChunks = 128,
    this.maxSamples = 250000,
  }) {
    if (chunkSize <= 0 || maxChunks < 0 || maxSamples < 0) {
      throw ArgumentError('Invalid ink batch cache limits');
    }
  }

  final int chunkSize, maxChunks, maxSamples;
  final Map<(String, String), _Batch> _entries = {};
  // Only admitted pictures own membership. Keep it across repaints so a
  // local edit need not re-hash every visible stroke on each pointer move.
  final Map<String, Map<String, String>> _groups = {};
  int _samples = 0;
  int hits = 0, recordings = 0, bypassedStrokes = 0;
  int get entryCount => _entries.length;
  int get sampleCount => _samples;

  /// Whether this page's admitted parent chunks already own the ink record.
  bool containsObject(String pageId, String objectId) =>
      _groups[pageId]?.containsKey(objectId) == true;
  // Retain the original per-stroke records owned by admitted chunks. A first
  // mixed drag can rebuild the ordered parent chunks from these records without
  // regenerating material. These are additional bounded Picture handles, not
  // extra parent slots or sample admission; empty strokes still cost one unit.
  final Map<(String, String), _StrokePicture> _strokePictures = {};
  int _strokeSamples = 0;
  // Only changed parent membership or newly recorded leaves can create orphans.
  // Keep pruning at the operation boundary, including failed recordings.
  bool _strokeMembershipChanged = false;
  int get strokePictureCount => _strokePictures.length;
  int get strokeSampleCount => _strokeSamples;

  /// Parent membership does not imply a separate reusable stroke picture.
  /// Short-stroke pages can exhaust the handle limit before the sample budget.
  bool hasStrokePicture(String pageId, String objectId) =>
      _strokePictures.containsKey((pageId, objectId));
  int get maxStrokePictures => maxChunks * chunkSize;

  /// Compare a shared translation with only double-rounding tolerance.
  /// Document positions remain untouched; this controls display-list reuse.
  static bool sameTranslatedPosition(Offset actual, Offset expected) {
    // Subtracting the first object's origin can round a common translation
    // differently from adding it to another origin. Admit only double-rounding
    // noise (four machine epsilons), never a visible displacement.
    bool same(double a, double b) =>
        a.isFinite &&
        b.isFinite &&
        (a == b ||
            (a - b).abs() <=
                8.881784197001252e-16 *
                    math.max(1, math.max(a.abs(), b.abs())));
    return same(actual.dx, expected.dx) && same(actual.dy, expected.dy);
  }

  /// Paint an already admitted stroke without changing ownership or budgets.
  /// A retained compositing run may use the original world-space record even
  /// when another run from this page is drawn by a different render object.
  bool paintRecordedStroke(Canvas canvas, String pageId, NoteObject object) {
    final previous = _strokePictures[(pageId, object.id)];
    if (previous == null || !_Batch._sameLocalFrame(previous.object, object)) {
      return false;
    }
    final delta = object.position - previous.object.position;
    if (!delta.dx.isFinite || !delta.dy.isFinite) return false;
    canvas.save();
    canvas.translate(delta.dx, delta.dy);
    canvas.drawPicture(previous.picture);
    canvas.restore();
    return true;
  }

  /// Paint a run only when complete admitted parents cover its exact original
  /// objects in order. This is read-only and uses recorded positions, not a
  /// parent's later translation; the retained run owns its external transform.
  /// A missing member returns false before anything is drawn.
  bool paintRecordedRun(
    Canvas canvas,
    String pageId,
    List<NoteObject> objects,
  ) {
    if (objects.isEmpty) return false;
    final batches = <_Batch>[];
    for (var start = 0; start < objects.length;) {
      final batch = _entries[(pageId, objects[start].id)];
      if (batch == null || !batch.matchesRecordedAt(objects, start)) {
        return false;
      }
      batches.add(batch);
      start += batch._recordedObjects.length;
    }
    for (final batch in batches) {
      canvas.drawPicture(batch.picture);
    }
    return true;
  }

  void _removeStroke((String, String) key) {
    final old = _strokePictures.remove(key);
    if (old != null) {
      _strokeSamples -= old.samples;
      old.picture.dispose();
    }
  }

  void _pruneStrokePictures() {
    if (!_strokeMembershipChanged) return;
    _strokeMembershipChanged = false;
    for (final key
        in _strokePictures.keys
            .where((key) => _groups[key.$1]?.containsKey(key.$2) != true)
            .toList()) {
      _removeStroke(key);
    }
  }

  void _paintStroke(
    Canvas canvas,
    String pageId,
    NoteObject object,
    void Function(Canvas, NoteObject) draw, {
    required bool mayRecord,
    void Function(Canvas, NoteObject)? drawUncached,
  }) {
    final key = (pageId, object.id);
    final previous = _strokePictures[key];
    if (paintRecordedStroke(canvas, pageId, object)) return;
    if (previous != null) _removeStroke(key);
    final samples = math.max(1, object.points.length);
    if (!mayRecord ||
        _strokePictures.length >= maxStrokePictures ||
        _strokeSamples + samples > maxSamples) {
      (drawUncached ?? draw)(canvas, object);
      return;
    }
    final recorder = PictureRecorder();
    try {
      draw(Canvas(recorder), object);
    } catch (_) {
      recorder.endRecording().dispose();
      rethrow;
    }
    final picture = recorder.endRecording();
    _strokePictures[key] = _StrokePicture(object, picture, samples);
    _strokeMembershipChanged = true;
    _strokeSamples += samples;
    canvas.drawPicture(picture);
  }

  void _remove((String, String) key) {
    final old = _entries.remove(key);
    if (old != null) {
      _strokeMembershipChanged = true;
      final groups = _groups[key.$1]!;
      for (final object in old.objects) {
        if (groups[object.id] == key.$2) groups.remove(object.id);
      }
      if (groups.isEmpty) _groups.remove(key.$1);
      _samples -= old.samples;
      old.picture.dispose();
    }
  }

  void _admit((String, String) key, _Batch batch) {
    _entries[key] = batch;
    final groups = _groups[key.$1] ??= {};
    for (final object in batch.objects) {
      groups[object.id] = key.$2;
    }
    _samples += batch.samples;
    recordings++;
  }

  /// Keep admitted chunks for visible pages and release offscreen budgets.
  void retainPages(Set<String> pageIds) {
    for (final key
        in _entries.keys.where((key) => !pageIds.contains(key.$1)).toList()) {
      _remove(key);
    }
    _pruneStrokePictures();
  }

  /// Strokes without an individual picture may use an existing secondary
  /// material cache, including strokes inside an admitted parent chunk. Without
  /// [drawUncached], callers retain the original direct-drawing contract.
  void paint(
    Canvas canvas,
    String pageId,
    List<NoteObject> objects,
    void Function(Canvas, NoteObject) draw, {
    bool Function(NoteObject)? mayPaintInk,
    void Function(Canvas, NoteObject)? drawUncached,
  }) {
    try {
      _paint(
        canvas,
        pageId,
        objects,
        draw,
        mayPaintInk: mayPaintInk,
        drawUncached: drawUncached ?? draw,
      );
    } finally {
      _pruneStrokePictures();
    }
  }

  /// Prepare whole-page membership and admitted pictures without drawing an
  /// output. Retained runs already own unchanged overflow; only their actual
  /// repaint should render strokes that cannot enter this bounded cache.
  void prepare(
    String pageId,
    List<NoteObject> objects,
    void Function(Canvas, NoteObject) draw, {
    bool Function(NoteObject)? mayPaintInk,
    void Function(Canvas, NoteObject)? drawUncached,
  }) {
    try {
      _paint(
        null,
        pageId,
        objects,
        draw,
        mayPaintInk: mayPaintInk,
        drawUncached: drawUncached ?? draw,
      );
    } finally {
      _pruneStrokePictures();
    }
  }

  void _paint(
    Canvas? canvas,
    String pageId,
    List<NoteObject> objects,
    void Function(Canvas, NoteObject) draw, {
    bool Function(NoteObject)? mayPaintInk,
    required void Function(Canvas, NoteObject) drawUncached,
  }) {
    // Visibility is a pure object query. Reuse it while forming homogeneous
    // runs and packing, rather than remeasuring geometry at every comparison.
    if (mayPaintInk != null) {
      final query = mayPaintInk;
      final visible = Map<NoteObject, bool>.identity();
      mayPaintInk = (object) =>
          visible.putIfAbsent(object, () => query(object));
    }
    // Retain admitted chunk membership across edits. Array-index keys shift
    // every later chunk after a deletion near the front of a page. Stable
    // object IDs let those later display lists survive without retaining an
    // unbounded, separate membership table for uncached pages/objects.
    final previousGroups = _groups[pageId] ?? const <String, String>{};
    final chunks = <(int, List<NoteObject>)>[];
    for (var i = 0; i < objects.length;) {
      if (objects[i].type != ObjectType.ink) {
        i++;
        continue;
      }
      final start = i;
      final group = previousGroups[objects[i].id];
      final retained = _entries[(pageId, objects[i].id)];
      if (retained != null &&
          retained.matchesAt(objects, start) &&
          (mayPaintInk == null ||
              retained.objects.every(
                (object) => mayPaintInk!(object) == mayPaintInk(objects[start]),
              ))) {
        final end = start + retained.objects.length;
        // A short tail can absorb newly appended ink; leave it to the
        // grouping loop in that case. A complete run needs no new sublist.
        if (retained.objects.length >= chunkSize ||
            end == objects.length ||
            objects[end].type != ObjectType.ink ||
            previousGroups[objects[end].id] != null) {
          chunks.add((start, retained.objects));
          i = end;
          continue;
        }
      }
      final previousSize = group == null
          ? 0
          : _entries[(pageId, group)]!.objects.length;
      i++;
      while (i < objects.length && objects[i].type == ObjectType.ink) {
        final nextGroup = previousGroups[objects[i].id];
        // Do not seal visible ink together with a fully offscreen prefix.
        // Splitting at this boundary lets the latter release its sample budget.
        if (mayPaintInk != null &&
            mayPaintInk(objects[i]) != mayPaintInk(objects[start])) {
          break;
        }
        // Packed prefixes retain their full membership. Only the unsealed tail
        // and new groups use the small recording size.
        if (i - start >= chunkSize &&
            (group == null ||
                nextGroup != group ||
                i - start >= previousSize)) {
          break;
        }
        // A new object may extend an existing incomplete chunk (notably the
        // live page tail), but never consumes the next retained chunk.
        if (nextGroup != null && nextGroup != group) break;
        i++;
      }
      // During a drag the same stroke can change on every frame. Give its
      // unchanged neighbours their own pictures on the first replacement,
      // rather than recording their geometry again on every move.
      if (retained != null) {
        final runs = retained.translationRuns(objects, start, i);
        if (runs != null) {
          chunks.addAll(runs);
          continue;
        }
        final old = retained.objects;
        var left = 0;
        final length = i - start;
        while (left < old.length &&
            left < length &&
            identical(old[left], objects[start + left])) {
          left++;
        }
        if (left < old.length &&
            left < length &&
            old[left].id == objects[start + left].id) {
          var right = 0;
          while (right < old.length - left - 1 &&
              right < length - left - 1 &&
              identical(old[old.length - 1 - right], objects[i - 1 - right])) {
            right++;
          }
          if (left > 0) {
            chunks.add((start, objects.sublist(start, start + left)));
          }
          chunks.add((start + left, objects.sublist(start + left, i - right)));
          if (right > 0) chunks.add((i - right, objects.sublist(i - right, i)));
          continue;
        }
      }
      chunks.add((start, objects.sublist(start, i)));
    }
    var live = {for (final chunk in chunks) (pageId, chunk.$2.first.id)};
    // Normal deserialization rejects duplicate object IDs. If a programmatic
    // caller violates that contract, duplicate chunk keys must never reuse the
    // wrong picture: fall back to direct, ordered drawing for this page.
    if (live.length != chunks.length) {
      for (final key
          in _entries.keys.where((key) => key.$1 == pageId).toList()) {
        _remove(key);
      }
      if (canvas != null) {
        for (final object in objects) {
          if (object.type == ObjectType.ink) bypassedStrokes++;
          drawUncached(canvas, object);
        }
      }
      return;
    }
    if (mayPaintInk != null) {
      final visibleIds = {
        for (final object in objects)
          if (object.type == ObjectType.ink && mayPaintInk(object)) object.id,
      };
      for (final key
          in _strokePictures.keys
              .where((key) => key.$1 == pageId && !visibleIds.contains(key.$2))
              .toList()) {
        _removeStroke(key);
      }
    }
    _packStablePrefix(pageId, chunks, mayPaintInk);
    live = {for (final chunk in chunks) (pageId, chunk.$2.first.id)};
    for (final key
        in _entries.keys
            .where((key) => key.$1 == pageId && !live.contains(key))
            .toList()) {
      _remove(key);
    }
    // Invalidate changed chunks before admission so deleted/replaced geometry
    // releases its budget even when its replacement occurs late in the page.
    for (final chunk in chunks) {
      final key = (pageId, chunk.$2.first.id);
      final old = _entries[key];
      if (old != null &&
          !old.matches(chunk.$2) &&
          !old.reuseTranslation(chunk.$2)) {
        _remove(key);
      }
    }
    var nextObject = 0;
    var releasedOffscreen = false;
    void releaseOffscreen() {
      if (releasedOffscreen || mayPaintInk == null) return;
      releasedOffscreen = true;
      for (final key
          in _entries.keys.where((key) => key.$1 == pageId).toList()) {
        final batch = _entries[key]!;
        if (!batch.objects.any(mayPaintInk)) {
          // Release the leaf budget too, before recording the newly visible
          // chunk. Other invalidated leaves survive until this paint finishes
          // so mixed translation runs can reuse them.
          for (final object in batch.objects) {
            _removeStroke((pageId, object.id));
          }
          _remove(key);
        }
      }
    }

    for (final chunk in chunks) {
      while (nextObject < chunk.$1) {
        final object = objects[nextObject++];
        if (canvas != null) draw(canvas, object);
      }
      nextObject = chunk.$1 + chunk.$2.length;
      // Skip only complete, offscreen groups. A retained picture always
      // contains its full group, so revealing more of it never shows holes.
      if (mayPaintInk != null && !chunk.$2.any(mayPaintInk)) continue;
      final key = (pageId, chunk.$2.first.id);
      var batch = _entries[key];
      if (batch != null) {
        hits++;
      } else {
        final samples = chunk.$2.fold<int>(0, (n, o) => n + o.points.length);
        if (_entries.length >= maxChunks || _samples + samples > maxSamples) {
          releaseOffscreen();
        }
        if (_entries.length < maxChunks && _samples + samples <= maxSamples) {
          final recorder = PictureRecorder();
          final recordingCanvas = Canvas(recorder);
          try {
            for (final object in chunk.$2) {
              _paintStroke(
                recordingCanvas,
                pageId,
                object,
                draw,
                mayRecord: true,
                drawUncached: drawUncached,
              );
            }
            batch = _Batch(chunk.$2, recorder.endRecording(), samples);
          } catch (_) {
            recorder.endRecording().dispose();
            rethrow;
          }
          _admit(key, batch);
        }
      }
      if (batch != null) {
        if (canvas != null) batch.paint(canvas);
      } else if (canvas != null) {
        bypassedStrokes += chunk.$2.length;
        for (final object in chunk.$2) {
          _paintStroke(canvas, pageId, object, drawUncached, mayRecord: false);
        }
      }
    }
    while (nextObject < objects.length) {
      final object = objects[nextObject++];
      if (canvas != null) draw(canvas, object);
    }
  }

  // Reclaim display-list slots, not sample budget. Never compete with other
  // visible pages, and leave an ordinary small tail for the next append. On a
  // warm page joining two Pictures does not invoke the stroke renderer at all.
  void _packStablePrefix(
    String pageId,
    List<(int, List<NoteObject>)> chunks,
    bool Function(NoteObject)? mayPaintInk,
  ) {
    var otherChunks = 0;
    var otherSamples = 0;
    for (final entry in _entries.entries) {
      if (entry.key.$1 == pageId) continue;
      otherChunks++;
      otherSamples += entry.value.samples;
    }
    final slots = maxChunks - otherChunks;
    if (slots < 2 || chunks.length <= slots) return;
    final pageSamples = chunks.fold<int>(
      0,
      (sum, chunk) =>
          sum + chunk.$2.fold<int>(0, (n, o) => n + o.points.length),
    );
    // An oversized page can still retain its already admitted prefix when a
    // mixed selection splits it. Only coalesce inherited members in that case:
    // metadata packing must not promote cold overflow or enlarge sample limits.
    final overSamples = otherSamples + pageSamples > maxSamples;
    final admittedIds = overSamples ? _groups[pageId]?.keys.toSet() : null;
    if (overSamples && (admittedIds == null || admittedIds.isEmpty)) return;
    final inherited = Map<List<NoteObject>, bool>.identity();
    bool owns(List<NoteObject> values) => inherited.putIfAbsent(
      values,
      () => values.every((object) => admittedIds!.contains(object.id)),
    );

    _Batch? retained(List<NoteObject> objects) {
      final batch = _entries[(pageId, objects.first.id)];
      return batch != null && batch.matches(objects) ? batch : null;
    }

    while (chunks.length > slots) {
      var best = -1;
      var bestLength = 0;
      var bestRetained = false;
      // Excluding the last chunk keeps appending independent of packed size.
      for (var i = 0; i + 2 < chunks.length; i++) {
        final a = chunks[i], b = chunks[i + 1];
        if (a.$1 + a.$2.length != b.$1) continue; // Non-ink separator.
        if (mayPaintInk != null &&
            mayPaintInk(a.$2.first) != mayPaintInk(b.$2.first)) {
          continue;
        }
        if (overSamples && (!owns(a.$2) || !owns(b.$2))) continue;
        final left = retained(a.$2), right = retained(b.$2);
        // Never redraw a retained prefix merely to absorb an uncached group.
        if ((left == null) != (right == null)) continue;
        final length = a.$2.length + b.$2.length;
        final warm = left != null;
        if (best < 0 ||
            (warm && !bestRetained) ||
            (warm == bestRetained && length < bestLength)) {
          best = i;
          bestLength = length;
          bestRetained = warm;
        }
      }
      if (best < 0) return;
      final a = chunks[best], b = chunks[best + 1];
      final joined = [...a.$2, ...b.$2];
      final left = retained(a.$2), right = retained(b.$2);
      if (left != null && right != null) {
        final recorder = PictureRecorder();
        final canvas = Canvas(recorder);
        left.paint(canvas);
        right.paint(canvas);
        final picture = recorder.endRecording();
        final samples = left.samples + right.samples;
        _remove((pageId, a.$2.first.id));
        _remove((pageId, b.$2.first.id));
        _admit((pageId, joined.first.id), _Batch(joined, picture, samples));
      }
      if (overSamples) inherited[joined] = true;
      chunks[best] = (a.$1, joined);
      chunks.removeAt(best + 1);
    }
  }

  void clear() {
    for (final batch in _entries.values) {
      batch.picture.dispose();
    }
    _entries.clear();
    _groups.clear();
    _samples = 0;
    for (final stroke in _strokePictures.values) {
      stroke.picture.dispose();
    }
    _strokePictures.clear();
    _strokeSamples = 0;
    _strokeMembershipChanged = false;
  }

  void dispose() => clear();
}

class _Batch {
  _Batch(this.objects, this.picture, this.samples) : _recordedObjects = objects;
  List<NoteObject> objects;
  final List<NoteObject> _recordedObjects;
  final Picture picture;
  final int samples;
  Offset _translation = Offset.zero;

  /// Split a mixed selection into contiguous runs that share one translation.
  /// Once recorded, moving runs and their stationary neighbours can each reuse
  /// their own picture; order and non-ink separators remain unchanged.
  List<(int, List<NoteObject>)>? translationRuns(
    List<NoteObject> other,
    int start,
    int end,
  ) {
    if (end - start != objects.length || objects.length < 2) return null;
    for (var i = 0; i < objects.length; i++) {
      if (!_sameLocalFrame(objects[i], other[start + i])) return null;
    }
    final runs = <(int, List<NoteObject>)>[];
    var runStart = 0;
    var delta = other[start].position - objects.first.position;
    if (!delta.dx.isFinite || !delta.dy.isFinite) return null;
    for (var i = 1; i < objects.length; i++) {
      if (InkBatchCache.sameTranslatedPosition(
        other[start + i].position,
        objects[i].position + delta,
      )) {
        continue;
      }
      runs.add((start + runStart, other.sublist(start + runStart, start + i)));
      runStart = i;
      delta = other[start + i].position - objects[i].position;
      if (!delta.dx.isFinite || !delta.dy.isFinite) return null;
    }
    if (runs.isEmpty) return null;
    runs.add((start + runStart, other.sublist(start + runStart, end)));
    return runs;
  }

  static bool _sameLocalFrame(NoteObject before, NoteObject after) =>
      before.id == after.id &&
      before.hasSameInkAppearance(after) &&
      before.width == after.width &&
      before.height == after.height &&
      before.scaleX == after.scaleX &&
      before.scaleY == after.scaleY &&
      before.rotation == after.rotation;

  /// Reuse the original display list, never a chain of transformed pictures.
  /// The entire chunk must move together with unchanged local ink and order.
  bool reuseTranslation(List<NoteObject> other) {
    if (other.length != _recordedObjects.length) return false;
    final delta = other.first.position - _recordedObjects.first.position;
    if (!delta.dx.isFinite || !delta.dy.isFinite) return false;
    for (var i = 0; i < other.length; i++) {
      final before = _recordedObjects[i], after = other[i];
      if (!_sameLocalFrame(before, after) ||
          !InkBatchCache.sameTranslatedPosition(
            after.position,
            before.position + delta,
          )) {
        return false;
      }
    }
    objects = other;
    _translation = delta;
    return true;
  }

  void paint(Canvas canvas) {
    if (_translation == Offset.zero) {
      canvas.drawPicture(picture);
    } else {
      canvas.save();
      canvas.translate(_translation.dx, _translation.dy);
      canvas.drawPicture(picture);
      canvas.restore();
    }
  }

  bool matches(List<NoteObject> other) {
    return identical(objects, other) ||
        (objects.length == other.length && matchesAt(other, 0));
  }

  bool matchesAt(List<NoteObject> other, int start) {
    if (objects.length > other.length - start) return false;
    for (var i = 0; i < objects.length; i++) {
      if (!identical(objects[i], other[start + i])) return false;
    }
    return true;
  }

  bool matchesRecordedAt(List<NoteObject> other, int start) {
    if (_recordedObjects.length > other.length - start) return false;
    for (var i = 0; i < _recordedObjects.length; i++) {
      if (!identical(_recordedObjects[i], other[start + i])) return false;
    }
    return true;
  }
}

class _StrokePicture {
  _StrokePicture(this.object, this.picture, this.samples);
  final NoteObject object;
  final Picture picture;
  final int samples;
}
