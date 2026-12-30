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
  // A page owns its admitted plan and each member's optional leaf picture.
  // Cold/overflow objects live only in the current operation's ordered chunks.
  final Map<String, _PagePlan> _pages = {};
  int _entryCount = 0;
  int _samples = 0;
  int hits = 0, recordings = 0, bypassedStrokes = 0;
  int get entryCount => _entryCount;
  int get sampleCount => _samples;

  /// Whether this page's admitted parent chunks already own the ink record.
  bool containsObject(String pageId, String objectId) =>
      _pages[pageId]?.members[objectId]?.owner != null;
  // Retain the original per-stroke records owned by admitted chunks. A first
  // mixed drag can rebuild the ordered parent chunks from these records without
  // regenerating material. These are additional bounded Picture handles, not
  // extra parent slots or sample admission; empty strokes still cost one unit.
  int _strokePictureCount = 0;
  int _strokeSamples = 0;
  // Only changed parent membership or newly recorded leaves can create orphans.
  // Keep pruning at the operation boundary, including failed recordings.
  int get strokePictureCount => _strokePictureCount;
  int get strokeSampleCount => _strokeSamples;

  /// Parent membership does not imply a separate reusable stroke picture.
  /// Short-stroke pages can exhaust the handle limit before the sample budget.
  bool hasStrokePicture(String pageId, String objectId) =>
      _pages[pageId]?.members[objectId]?.stroke != null;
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
    final previous = _pages[pageId]?.members[object.id]?.stroke;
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
      final batch = _pages[pageId]?.entries[objects[start].id];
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

  void _removeStroke(_PagePlan page, String id) {
    final member = page.members[id];
    final old = member?.stroke;
    if (old != null) {
      member!.stroke = null;
      _strokeSamples -= old.samples;
      _strokePictureCount--;
      old.picture.dispose();
    }
    if (member?.owner == null) page.members.remove(id);
  }

  void _pruneStrokePictures(String pageId) {
    final page = _pages[pageId];
    if (page == null) return;
    if (page.membershipChanged) {
      page.membershipChanged = false;
      for (final id
          in page.members.keys
              .where((id) => page.members[id]!.owner == null)
              .toList()) {
        _removeStroke(page, id);
      }
    }
    if (page.entries.isEmpty) _pages.remove(pageId);
  }

  void _paintStroke(
    Canvas canvas,
    String pageId,
    NoteObject object,
    void Function(Canvas, NoteObject) draw, {
    required bool mayRecord,
    void Function(Canvas, NoteObject)? drawUncached,
  }) {
    final page = _pages[pageId]!;
    final previous = page.members[object.id]?.stroke;
    if (paintRecordedStroke(canvas, pageId, object)) return;
    if (previous != null) _removeStroke(page, object.id);
    final samples = math.max(1, object.points.length);
    if (!mayRecord ||
        _strokePictureCount >= maxStrokePictures ||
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
    (page.members[object.id] ??= _Member()).stroke = _StrokePicture(
      object,
      picture,
      samples,
    );
    page.membershipChanged = true;
    _strokePictureCount++;
    _strokeSamples += samples;
    canvas.drawPicture(picture);
  }

  void _remove(_PagePlan page, String id) {
    final old = page.entries.remove(id);
    if (old == null) return;
    page.membershipChanged = true;
    for (final object in old.objects) {
      final member = page.members[object.id];
      if (identical(member?.owner, old)) member!.owner = null;
    }
    _entryCount--;
    _samples -= old.samples;
    old.picture.dispose();
  }

  void _admit(_PagePlan page, _Batch batch) {
    page.entries[batch.objects.first.id] = batch;
    for (final object in batch.objects) {
      (page.members[object.id] ??= _Member()).owner = batch;
    }
    _entryCount++;
    _samples += batch.samples;
    recordings++;
  }

  void clearPage(String pageId) {
    final page = _pages.remove(pageId);
    if (page == null) return;
    for (final batch in page.entries.values) {
      _entryCount--;
      _samples -= batch.samples;
      batch.picture.dispose();
    }
    for (final member in page.members.values) {
      final stroke = member.stroke;
      if (stroke == null) continue;
      _strokePictureCount--;
      _strokeSamples -= stroke.samples;
      stroke.picture.dispose();
    }
  }

  /// Keep admitted chunks for visible pages and release offscreen budgets.
  void retainPages(Set<String> pageIds) {
    for (final pageId
        in _pages.keys.where((id) => !pageIds.contains(id)).toList()) {
      clearPage(pageId);
    }
  }

  /// Strokes without an individual picture may use an existing secondary
  /// material cache, including strokes inside an admitted parent chunk. Without
  /// [drawUncached], callers retain the original direct-drawing contract.
  /// A null canvas admits reusable pictures without painting cold overflow.
  void paint(
    Canvas? canvas,
    String pageId,
    List<NoteObject> objects,
    void Function(Canvas, NoteObject) draw, {
    bool Function(NoteObject)? mayPaintInk,
    void Function(Canvas, NoteObject)? drawUncached,
    Object? appearance,
  }) {
    if (_pages[pageId]?.appearance != appearance) clearPage(pageId);
    final page = _pages.putIfAbsent(pageId, () => _PagePlan(appearance));
    try {
      _paint(
        page,
        canvas,
        pageId,
        objects,
        draw,
        mayPaintInk: mayPaintInk,
        drawUncached: drawUncached ?? draw,
      );
    } finally {
      _pruneStrokePictures(pageId);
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
  }) => paint(
    null,
    pageId,
    objects,
    draw,
    mayPaintInk: mayPaintInk,
    drawUncached: drawUncached,
  );

  void _paint(
    _PagePlan page,
    Canvas? canvas,
    String pageId,
    List<NoteObject> objects,
    void Function(Canvas, NoteObject) draw, {
    bool Function(NoteObject)? mayPaintInk,
    required void Function(Canvas, NoteObject) drawUncached,
  }) {
    // Retain admitted chunk membership across edits. Array-index keys shift
    // every later chunk after a deletion near the front of a page. Stable
    // object IDs let those later display lists survive without retaining an
    // unbounded, separate membership table for uncached pages/objects.
    final members = page.members;
    final chunks = <_Chunk>[];
    _Chunk chunkAt(int start, List<NoteObject> values) {
      final retained = page.entries[values.first.id];
      return _Chunk(
        start,
        values,
        mayPaintInk == null || mayPaintInk(values.first),
        identical(retained?.objects, values)
            ? retained!.samples
            : values.fold<int>(0, (sum, object) => sum + object.points.length),
      );
    }

    for (var i = 0; i < objects.length;) {
      if (objects[i].type != ObjectType.ink) {
        i++;
        continue;
      }
      final start = i;
      final group = members[objects[i].id]?.owner;
      final retained = page.entries[objects[i].id];
      if (retained != null &&
          retained.matchesAt(objects, start) &&
          (mayPaintInk == null ||
              retained.objects.every(
                (object) => mayPaintInk(object) == mayPaintInk(objects[start]),
              ))) {
        final end = start + retained.objects.length;
        // A short tail can absorb newly appended ink; leave it to the
        // grouping loop in that case. A complete run needs no new sublist.
        if (retained.objects.length >= chunkSize ||
            end == objects.length ||
            objects[end].type != ObjectType.ink ||
            members[objects[end].id]?.owner != null) {
          chunks.add(chunkAt(start, retained.objects));
          i = end;
          continue;
        }
      }
      final previousSize = group?.objects.length ?? 0;
      i++;
      while (i < objects.length && objects[i].type == ObjectType.ink) {
        final nextGroup = members[objects[i].id]?.owner;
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
          chunks.addAll(runs.map((run) => chunkAt(run.$1, run.$2)));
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
            chunks.add(chunkAt(start, objects.sublist(start, start + left)));
          }
          chunks.add(
            chunkAt(start + left, objects.sublist(start + left, i - right)),
          );
          if (right > 0) {
            chunks.add(chunkAt(i - right, objects.sublist(i - right, i)));
          }
          continue;
        }
      }
      chunks.add(chunkAt(start, objects.sublist(start, i)));
    }
    var live = {for (final chunk in chunks) chunk.objects.first.id};
    // Normal deserialization rejects duplicate object IDs. If a programmatic
    // caller violates that contract, duplicate chunk keys must never reuse the
    // wrong picture: fall back to direct, ordered drawing for this page.
    if (live.length != chunks.length) {
      for (final id in page.entries.keys.toList()) {
        _remove(page, id);
      }
      if (canvas != null) {
        for (final object in objects) {
          if (object.type == ObjectType.ink) bypassedStrokes++;
          drawUncached(canvas, object);
        }
      }
      return;
    }
    _packStablePrefix(page, chunks);
    live = {for (final chunk in chunks) chunk.objects.first.id};
    for (final id
        in page.entries.keys.where((id) => !live.contains(id)).toList()) {
      _remove(page, id);
    }
    // Invalidate changed chunks before admission so deleted/replaced geometry
    // releases its budget even when its replacement occurs late in the page.
    final offscreen = <String>[];
    for (final chunk in chunks) {
      final key = chunk.objects.first.id;
      final old = page.entries[key];
      if (old != null &&
          !old.matches(chunk.objects) &&
          !old.reuseTranslation(chunk.objects)) {
        _remove(page, key);
      }
      if (!chunk.visible) {
        for (final object in chunk.objects) {
          _removeStroke(page, object.id);
        }
        if (page.entries.containsKey(key)) offscreen.add(key);
      }
    }
    var nextObject = 0;
    for (final chunk in chunks) {
      while (nextObject < chunk.start) {
        final object = objects[nextObject++];
        if (canvas != null) draw(canvas, object);
      }
      nextObject = chunk.start + chunk.objects.length;
      // Skip only complete, offscreen groups. A retained picture always
      // contains its full group, so revealing more of it never shows holes.
      if (!chunk.visible) continue;
      final key = chunk.objects.first.id;
      var batch = page.entries[key];
      if (batch != null) {
        hits++;
      } else {
        final samples = chunk.samples;
        if (_entryCount >= maxChunks || _samples + samples > maxSamples) {
          for (final id in offscreen) {
            _remove(page, id);
          }
          offscreen.clear();
        }
        if (_entryCount < maxChunks && _samples + samples <= maxSamples) {
          final recorder = PictureRecorder();
          final recordingCanvas = Canvas(recorder);
          try {
            for (final object in chunk.objects) {
              _paintStroke(
                recordingCanvas,
                pageId,
                object,
                draw,
                mayRecord: true,
                drawUncached: drawUncached,
              );
            }
            batch = _Batch(chunk.objects, recorder.endRecording(), samples);
          } catch (_) {
            recorder.endRecording().dispose();
            rethrow;
          }
          _admit(page, batch);
        }
      }
      if (batch != null) {
        if (canvas != null) batch.paint(canvas);
      } else if (canvas != null) {
        bypassedStrokes += chunk.objects.length;
        for (final object in chunk.objects) {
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
  void _packStablePrefix(_PagePlan page, List<_Chunk> chunks) {
    final slots = maxChunks - (_entryCount - page.entries.length);
    if (slots < 2 || chunks.length <= slots) return;
    final otherSamples =
        _samples -
        page.entries.values.fold<int>(0, (sum, batch) => sum + batch.samples);
    final pageSamples = chunks.fold<int>(
      0,
      (sum, chunk) => sum + chunk.samples,
    );
    // An oversized page can still retain its already admitted prefix when a
    // mixed selection splits it. Only coalesce inherited members in that case:
    // metadata packing must not promote cold overflow or enlarge sample limits.
    final overSamples = otherSamples + pageSamples > maxSamples;
    final inherited = Map<List<NoteObject>, bool>.identity();
    bool owns(List<NoteObject> values) => inherited.putIfAbsent(
      values,
      () => values.every((object) => page.members[object.id]?.owner != null),
    );

    _Batch? retained(List<NoteObject> objects) {
      final batch = page.entries[objects.first.id];
      return batch != null && batch.matches(objects) ? batch : null;
    }

    while (chunks.length > slots) {
      var best = -1;
      var bestLength = 0;
      var bestRetained = false;
      // Excluding the last chunk keeps appending independent of packed size.
      for (var i = 0; i + 2 < chunks.length; i++) {
        final a = chunks[i], b = chunks[i + 1];
        if (a.start + a.objects.length != b.start) {
          continue; // Non-ink separator.
        }
        if (a.visible != b.visible) {
          continue;
        }
        if (overSamples && (!owns(a.objects) || !owns(b.objects))) continue;
        final left = retained(a.objects), right = retained(b.objects);
        // Never redraw a retained prefix merely to absorb an uncached group.
        if ((left == null) != (right == null)) continue;
        final length = a.objects.length + b.objects.length;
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
      final joined = [...a.objects, ...b.objects];
      final left = retained(a.objects), right = retained(b.objects);
      if (left != null && right != null) {
        final recorder = PictureRecorder();
        final canvas = Canvas(recorder);
        left.paint(canvas);
        right.paint(canvas);
        final picture = recorder.endRecording();
        final samples = left.samples + right.samples;
        _remove(page, a.objects.first.id);
        _remove(page, b.objects.first.id);
        _admit(page, _Batch(joined, picture, samples));
      }
      if (overSamples) inherited[joined] = true;
      chunks[best] = _Chunk(a.start, joined, a.visible, a.samples + b.samples);
      chunks.removeAt(best + 1);
    }
  }

  void clear() {
    for (final pageId in _pages.keys.toList()) {
      clearPage(pageId);
    }
  }

  void dispose() => clear();
}

class _Chunk {
  const _Chunk(this.start, this.objects, this.visible, this.samples);
  final int start, samples;
  final List<NoteObject> objects;
  final bool visible;
}

// Membership and leaf lifetime have the same owner. A temporarily detached
// leaf survives only until the current plan is committed, allowing split runs
// to reuse its original material before obsolete members are released.
class _PagePlan {
  _PagePlan(this.appearance);
  final Object? appearance;
  final Map<String, _Batch> entries = {};
  final Map<String, _Member> members = {};
  bool membershipChanged = false;
}

class _Member {
  _Batch? owner;
  _StrokePicture? stroke;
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

  bool matchesAt(List<NoteObject> other, int start) =>
      _matchesAt(objects, other, start);

  bool matchesRecordedAt(List<NoteObject> other, int start) =>
      _matchesAt(_recordedObjects, other, start);

  static bool _matchesAt(
    List<NoteObject> source,
    List<NoteObject> other,
    int start,
  ) {
    if (source.length > other.length - start) return false;
    for (var i = 0; i < source.length; i++) {
      if (!identical(source[i], other[start + i])) return false;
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
