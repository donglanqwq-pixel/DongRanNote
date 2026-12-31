part of 'library_repository.dart';

/// Reserve all destinations before resolving links, including forward links.
class _CopyTarget {
  _CopyTarget(Notebook source)
    : pages = {for (final p in source.pages) p.id: newId('page')};

  final id = newId('note');
  final Map<String, String> pages;

  Future<Notebook> copy(
    Notebook source, {
    required Map<String, _CopyTarget> local,
    required Map<String, String> assetIds,
    required String? folderId,
    Map<String, _CopyTarget?> external = const {},
    _WorkSlice? slice,
  }) async {
    final budget = slice ?? _WorkSlice();
    final groups = <String, String>{};
    final strokes = <String, String>{};
    NoteLink? linkTo(NoteLink? link) {
      if (link == null) return null;
      final target = local[link.noteId] ?? external[link.noteId];
      final page = target?.pages[link.pageId];
      if (target == null || page == null) return link;
      return NoteLink(noteId: target.id, pageId: page, region: link.region);
    }

    NoteChapter chapter(NoteChapter c) => c.copyWith(
      id: newId('chapter'),
      pageId: pages[c.pageId]!,
      children: c.children.map(chapter).toList(),
    );

    final copied = <NotePage>[];
    for (final page in source.pages) {
      final objects = <NoteObject>[];
      for (final object in page.storedObjects) {
        final group = object.groupId;
        final stroke = object.crossPageId;
        objects.add(
          object.copyWith(
            id: newId('object'),
            groupId: group == null
                ? null
                : groups.putIfAbsent(group, () => newId('group')),
            crossPageId: stroke == null
                ? null
                : strokes.putIfAbsent(stroke, () => newId('stroke')),
            assetId: assetIds[object.assetId] ?? object.assetId,
            link: linkTo(object.link),
          ),
        );
        if (budget.expired) await budget.yieldToUI();
      }
      final background = assetIds[page.background.assetId];
      copied.add(
        page
            .withStoredObjects(objects)
            .copyWith(
              id: pages[page.id],
              background: background == null
                  ? null
                  : page.background.copyWith(assetId: background),
            ),
      );
      if (budget.expired) await budget.yieldToUI();
    }
    return source.copyWith(
      id: id,
      folderId: folderId,
      pages: copied,
      chapters: source.chapters.map(chapter).toList(),
    );
  }
}

class _WorkSlice {
  final _clock = Stopwatch()..start();
  bool get expired => _clock.elapsedMicroseconds >= 4000;
  Future<void> yieldToUI() async {
    await yieldPageWork();
    _clock.reset();
  }
}

/// Only incoming originals need reconciliation. Local copies share their IDs.
class _IncomingMedia {
  _IncomingMedia(this._existing);

  final Map<String, AssetRecord> _existing;
  Map<String, AssetRecord>? _changed;
  Map<String, AssetRecord> get assets => _changed ?? _existing;
  final records = <String, Uint8List>{};
  final _byDigest = <String, String>{};
  final slice = _WorkSlice();

  Future<Map<String, String>> fromSnapshot(
    NoteSnapshotReader reader, {
    Set<String>? only,
    bool preserveIds = false,
  }) async {
    final selected = only == null
        ? reader.assets
        : {for (final id in only) id: reader.assets[id]!};
    final ids = await add(selected, {
      for (final id in selected.keys) id: await reader.readAsset(id),
    }, preserveIds: preserveIds);
    ids.removeWhere((before, after) => before == after);
    return ids;
  }

  Future<Map<String, String>> add(
    Map<String, AssetRecord> incoming,
    Map<String, Uint8List> bytes, {
    bool preserveIds = false,
  }) async {
    if (!preserveIds && _byDigest.isEmpty && incoming.isNotEmpty) {
      for (final asset in assets.values) {
        _byDigest.putIfAbsent(asset.sha256, () => asset.id);
        if (slice.expired) await slice.yieldToUI();
      }
    }
    final ids = <String, String>{};
    for (final asset in incoming.values) {
      final equivalent = preserveIds ? null : _byDigest[asset.sha256];
      if (equivalent != null) {
        ids[asset.id] = equivalent;
      } else {
        final held = assets[asset.id];
        final id = held != null && held.sha256 != asset.sha256
            ? newId('asset')
            : asset.id;
        ids[asset.id] = id;
        (_changed ??= Map.of(_existing))[id] = id == asset.id
            ? asset
            : AssetRecord(
                id: id,
                filename: asset.filename,
                mimeType: asset.mimeType,
                size: asset.size,
                sha256: asset.sha256,
              );
        _byDigest[asset.sha256] = id;
        records['asset/$id'] = bytes[asset.id]!;
      }
      if (slice.expired) await slice.yieldToUI();
    }
    return ids;
  }
}

extension on LibraryRepository {
  Future<List<Notebook>> _importArchives(
    List<LibrarySnapshot> archives, {
    Uint8List? recoveryBackup,
    bool native = false,
    String? folderId,
  }) async {
    // The first replacement keeps its exact IDs. Further files, even repeated
    // inputs, are distinct imports into that base. Publish once at the end.
    final base = recoveryBackup == null ? null : archives.first;
    final notes = {
      for (final note in base?.notebooks ?? const <Notebook>[]) note.id: note,
    };
    final folders = base == null
        ? Map.of(_folders)
        : {for (final f in base.folders) f.id: f};
    final settings = Map.of(base?.settings ?? _settings);
    final recent = Map.of(base?.recent ?? _recent);
    final media = _IncomingMedia(base == null ? _assets : Map.of(base.assets));
    if (base != null) {
      for (final e in base.assetBytes.entries) {
        media.records['asset/${e.key}'] = e.value;
      }
    }

    final external = <String, _CopyTarget?>{};
    final batches = [
      for (final archive in archives.skip(base == null ? 0 : 1))
        (archive, {for (final n in archive.notebooks) n.id: _CopyTarget(n)}),
    ];
    for (final (_, local) in batches) {
      for (final e in local.entries) {
        // Ambiguous external destinations keep the original link.
        external[e.key] = external.containsKey(e.key) ? null : e.value;
      }
    }
    for (final (archive, local) in batches) {
      final ids = {for (final f in archive.folders) f.id: newId('folder')};
      for (final f in archive.folders) {
        final id = ids[f.id]!;
        folders[id] = f.copyWith(id: id, parentId: ids[f.parentId]);
      }
      final assets = await media.add(archive.assets, archive.assetBytes);
      for (final source in archive.notebooks) {
        final target = local[source.id]!;
        notes[target.id] = await target.copy(
          source,
          local: local,
          external: external,
          assetIds: assets,
          folderId: ids[source.folderId] ?? folderId,
          slice: media.slice,
        );
        if (archive.recent[source.id] case final opened?) {
          recent[target.id] = opened;
        }
      }
      for (final e in archive.settings.entries) {
        settings.putIfAbsent(
          e.key,
          () => backgroundSettingKeys.contains(e.key) && e.value is String
              ? assets[e.value]
              : e.value,
        );
      }
    }
    if (native) {
      markImportPhase('remapped');
      if (kIsWeb) {
        for (final id in notes.keys) {
          notes[id] = await compactNotebookInk(notes[id]!);
        }
        markImportPhase('compacted');
      }
    } else {
      markLibraryPhase('backup.commit.begin');
    }
    await _publishNotes(
      notes,
      folders: folders,
      assets: media.assets,
      records: media.records,
      settings: settings,
      recent: recent,
      recoveryBackup: recoveryBackup,
    );
    return notes.values.toList();
  }
}

/// Unchanged historical pages retain their verified roots. Only identities
/// already in use outside the selection need new names.
Future<List<NotePage>> _restorePages(
  List<NotePage> source,
  Map<String, String> assets, {
  Iterable<NotePage> kept = const [],
}) async {
  final occupied = <String>{};
  final groups = <String, String?>{};
  final strokes = <String, String?>{};
  final slice = _WorkSlice();
  for (final page in kept) {
    for (final o in page.storedObjects) {
      occupied.add(o.id);
      if (o.groupId case final id?) groups[id] = null;
      if (o.crossPageId case final id?) strokes[id] = null;
      if (slice.expired) await slice.yieldToUI();
    }
  }
  final result = <NotePage>[];
  for (final page in source) {
    final background = assets[page.background.assetId];
    List<NoteObject>? objects;
    for (final (i, o) in page.storedObjects.indexed) {
      final asset = assets[o.assetId];
      final group = o.groupId;
      final stroke = o.crossPageId;
      final renameGroup = group != null && groups.containsKey(group);
      final renameStroke = stroke != null && strokes.containsKey(stroke);
      final renameObject = occupied.contains(o.id);
      if (asset != null || renameGroup || renameStroke || renameObject) {
        objects ??= page.storedObjects.toList();
        objects[i] = o.copyWith(
          id: renameObject ? newId('object') : o.id,
          groupId: renameGroup ? (groups[group] ??= newId('group')) : group,
          crossPageId: renameStroke
              ? (strokes[stroke] ??= newId('stroke'))
              : stroke,
          assetId: asset ?? o.assetId,
        );
      }
      if (slice.expired) await slice.yieldToUI();
    }
    result.add(
      objects == null && background == null
          ? page
          : (objects == null ? page : page.withStoredObjects(objects)).copyWith(
              background: background == null
                  ? null
                  : page.background.copyWith(assetId: background),
            ),
    );
  }
  return result;
}

/// Keep existing pages in place. Insert runs of missing pages after the nearest
/// surviving predecessor, or before the first survivor if there is none yet.
List<NotePage> _placeRecoveredPages(
  List<NotePage> current,
  List<String> order,
  List<NotePage> recovered,
) {
  final replacements = {for (final page in recovered) page.id: page};
  final pages = [for (final p in current) replacements[p.id] ?? p];
  var end = pages.length;
  while (end > 0 && pages[end - 1].automaticBlank) {
    end--;
  }
  final positions = {for (var i = 0; i < end; i++) pages[i].id: i};
  final insertions = <int, List<NotePage>>{};
  int? after;
  for (final (i, id) in order.indexed) {
    if (positions[id] case final index?) {
      after = index + 1;
    } else if (replacements[id] case final page?) {
      after ??=
          order.skip(i + 1).map((id) => positions[id]).nonNulls.firstOrNull ??
          i.clamp(0, end);
      (insertions[after] ??= []).add(page);
    }
  }
  if (insertions.isEmpty) return pages;
  return [
    for (final (i, page) in pages.indexed) ...[...?insertions[i], page],
    ...?insertions[pages.length],
  ];
}
