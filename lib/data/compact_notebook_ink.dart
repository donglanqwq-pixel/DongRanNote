import '../core/ink_compaction.dart';
import '../core/models.dart';
import 'library_models.dart';
import 'page_work_yield.dart'
    if (dart.library.js_interop) 'page_work_yield_web.dart';

Future<LibrarySnapshot> compactImportedNotes(
  LibrarySnapshot snapshot, {
  bool yieldToUi = true,
}) async => LibrarySnapshot(
  notebooks: [
    for (final note in snapshot.notebooks)
      await compactNotebookInk(note, yieldToUi: yieldToUi),
  ],
  folders: snapshot.folders,
  settings: snapshot.settings,
  assets: snapshot.assets,
  assetBytes: snapshot.assetBytes,
  recent: snapshot.recent,
);

/// Run after archive validation, before the imported model is committed. This
/// never edits the source archive, backup restores or an already-open history.
/// Yield between strokes by CPU time, not sample count. Already assessed
/// strokes are cheap, so a large imported sample count need not wait on timers.
Future<Notebook> compactNotebookInk(
  Notebook notebook, {
  bool yieldToUi = true,
}) async {
  const sliceMicroseconds = 4000;
  final slice = yieldToUi ? (Stopwatch()..start()) : null;
  var changed = false;
  final pages = <NotePage>[];
  final memo = _ImportCompactionMemo();
  for (final page in notebook.pages) {
    var pageChanged = false;
    final objects = <NoteObject>[];
    for (final object in page.storedObjects) {
      final next = memo.compact(object);
      objects.add(next);
      pageChanged |= !identical(next, object);
      if (slice != null && slice.elapsedMicroseconds >= sliceMicroseconds) {
        await yieldPageWork();
        slice.reset();
      }
    }
    pages.add(pageChanged ? page.withStoredObjects(objects) : page);
    changed |= pageChanged;
  }
  return changed ? notebook.copyWith(pages: pages) : notebook;
}

/// Copying a selection preserves the local samples, even when object IDs,
/// positions or groups change. Reuse only the immutable compaction result,
/// never another object's metadata. This cache lives for one imported note.
class _ImportCompactionMemo {
  static const _maxEntries = 768;
  static const _maxComparedSamples = 2048;
  final _recent =
      <(int, double, double, double, double), (NoteObject, NoteObject)>{};

  NoteObject compact(NoteObject object) {
    final points = object.points;
    if (object.type != ObjectType.ink ||
        object.inkCompacted ||
        points.length < 4 ||
        points.length > _maxComparedSamples) {
      return InkCompaction.compact(object);
    }
    // This is only a lookup bucket, not a proof of equivalence.
    final key = (
      points.length,
      points.first.x,
      points.first.y,
      points.last.x,
      points.last.y,
    );
    final entry = _recent.remove(key);
    if (entry case (final before, final after)
        when _geometryInputs(object) == _geometryInputs(before) &&
            _sameSamples(points, before.points)) {
      _recent[key] = entry;
      return object.copyWith(
        points: after.points,
        inkCompacted: after.inkCompacted,
      );
    }
    final result = InkCompaction.compact(object);
    _recent[key] = (object, result);
    if (_recent.length > _maxEntries) _recent.remove(_recent.keys.first);
    return result;
  }

  // Include the complete brush preset and both scale axes. Position, rotation,
  // and IDs do not enter InkCompaction's local geometry/error calculation.
  static Record _geometryInputs(NoteObject o) => (
    o.brush,
    o.color,
    o.strokeWidth,
    o.opacity,
    o.pressureEnabled,
    o.speedEnabled,
    o.tiltEnabled,
    o.tiltShading,
    o.inkVersion,
    o.smoothing,
    o.scaleX,
    o.scaleY,
  );

  static bool _sameSamples(List<InkPoint> a, List<InkPoint> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    bool same(double a, double b) =>
        a == b && (a != 0 || a.isNegative == b.isNegative);
    for (var i = 0; i < a.length; i++) {
      final x = a[i], y = b[i];
      if (!same(x.x, y.x) ||
          !same(x.y, y.y) ||
          !same(x.time, y.time) ||
          !same(x.pressure, y.pressure) ||
          !same(x.tilt, y.tilt) ||
          !same(x.orientation, y.orientation)) {
        return false;
      }
    }
    return true;
  }
}
