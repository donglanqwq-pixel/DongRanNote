import 'dart:typed_data';

import '../core/models.dart';
import 'library_models.dart';

/// Applied only to automatically captured, successfully committed note states.
class AutomaticSnapshotPolicy {
  /// Production defaults: capture changed saves at most every fifteen minutes;
  /// progressively thin older history rather than keeping only the newest 20.
  static final standard = AutomaticSnapshotPolicy(
    interval: const Duration(minutes: 15),
    maxPerNotebook: 20,
  );

  AutomaticSnapshotPolicy({required this.interval, this.maxPerNotebook}) {
    if (interval <= Duration.zero ||
        (maxPerNotebook != null && maxPerNotebook! <= 0)) {
      throw ArgumentError('Snapshot interval and retention must be positive');
    }
  }
  final Duration interval;

  /// Null retains every version; no time-based deletion is implied.
  final int? maxPerNotebook;

  /// Keep recent detail and long-term coverage within the version budget.
  /// Indices follow commit order, which also defines "recent" after clock edits.
  /// The first version and up to four newest versions are protected. Removing
  /// an interior version is cheapest when its neighbours cover little time
  /// relative to its age; older intervals therefore widen progressively.
  List<int> retainedIndices(List<DateTime> timestamps) {
    final limit = maxPerNotebook;
    final kept = List<int>.generate(timestamps.length, (index) => index);
    if (limit == null || kept.length <= limit) return kept;
    if (limit == 1) return [kept.last];
    final recent = limit > 4 ? 4 : limit - 1;
    final newest = timestamps.last;
    while (kept.length > limit) {
      var removeAt = 1;
      var lowestCost = double.infinity;
      for (var i = 1; i < kept.length - recent; i++) {
        final span = timestamps[kept[i + 1]]
            .difference(timestamps[kept[i - 1]])
            .inMicroseconds
            .abs();
        final age = newest.difference(timestamps[kept[i]]).inMicroseconds.abs();
        final denominator = age < interval.inMicroseconds
            ? interval.inMicroseconds
            : age;
        final cost = span / denominator;
        if (cost < lowestCost) {
          lowestCost = cost;
          removeAt = i;
        }
      }
      kept.removeAt(removeAt);
    }
    return kept;
  }
}

class NoteSnapshotInfo {
  const NoteSnapshotInfo({
    required this.id,
    required this.noteId,
    required this.createdAt,
    required this.title,
    required this.pageCount,
  });
  final String id, noteId, title;
  final DateTime createdAt;
  final int pageCount;
}

/// Root-only historical metadata. Added pages exist only in history; removed
/// pages exist only in the current notebook.
class NoteSnapshotPreview {
  NoteSnapshotPreview({
    required this.info,
    required List<String> pageIds,
    required Map<String, String> pageRoots,
    required Map<String, AssetRecord> assets,
    required Set<String> addedPageIds,
    required Set<String> changedPageIds,
    required Set<String> removedPageIds,
  }) : pageIds = List.unmodifiable(pageIds),
       pageRoots = Map.unmodifiable(pageRoots),
       assets = Map.unmodifiable(assets),
       addedPageIds = Set.unmodifiable(addedPageIds),
       changedPageIds = Set.unmodifiable(changedPageIds),
       removedPageIds = Set.unmodifiable(removedPageIds);
  final NoteSnapshotInfo info;
  final List<String> pageIds;
  final Map<String, String> pageRoots;
  final Map<String, AssetRecord> assets;
  final Set<String> addedPageIds, changedPageIds, removedPageIds;
}

class NoteSnapshotRestoreResult {
  const NoteSnapshotRestoreResult({
    required this.noteId,
    required this.previousSnapshotId,
    required this.revision,
    required this.title,
  });
  final String noteId, previousSnapshotId, title;
  final int revision;
}

class NoteSnapshotContent {
  NoteSnapshotContent(this.notebook, Map<String, AssetRecord> assets)
    : assets = Map.unmodifiable(assets);
  final Notebook notebook;
  final Map<String, AssetRecord> assets;
}

/// A single verified index for one operation. No mutable current-page state.
abstract interface class NoteSnapshotReader {
  Map<String, AssetRecord> get assets;
  Future<List<String>> visiblePageIds();
  Future<NotePage> readPage(String id, {bool Function()? shouldContinue});
  Future<Notebook> readNotebook();
  Future<Uint8List> readAsset(String id);
}

/// History is created inside ordinary atomic saves, never by a manual action.
/// Restoring protects the current saved state in the same transaction.
abstract interface class NoteSnapshotStore {
  Future<List<NoteSnapshotInfo>> listNoteSnapshots(String noteId);
  Future<NoteSnapshotReader> openNoteSnapshot(String noteId, String snapshotId);
  Future<NoteSnapshotContent> readNoteSnapshot(
    String noteId,
    String snapshotId,
  );
  Future<Uint8List> readNoteSnapshotAsset(
    String noteId,
    String snapshotId,
    String assetId,
  );
  Future<NoteSnapshotPreview> readNoteSnapshotPreview(
    String noteId,
    String snapshotId,
  );
  Future<String> commitNoteRestore(
    String noteId,
    Map<String, NotePage> pages, {
    required Map<String, Uint8List> records,
    Set<String> deletes = const {},
  });
}
