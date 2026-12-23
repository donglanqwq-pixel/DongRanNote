import 'dart:typed_data';

import '../core/models.dart';
import 'library_models.dart';
import 'note_sync_projection.dart';

enum NoteMergeChoice { local, remote, both }

class NoteMergeConflict {
  const NoteMergeConflict({
    required this.key,
    required this.label,
    required this.localPage,
    required this.remotePage,
    required this.allowBoth,
    required this.localSummary,
    required this.remoteSummary,
    this.pageId,
    this.localObject,
    this.remoteObject,
  });

  final String key, label, localSummary, remoteSummary;
  final NotePage? localPage, remotePage;
  final bool allowBoth;
  final String? pageId;
  final NoteObject? localObject, remoteObject;

  bool get isObject => localObject != null || remoteObject != null;
  bool get oneSidedObject =>
      isObject && (localObject == null || remoteObject == null);
}

/// A preparation only: neither construction nor resolution changes its inputs.
/// Objects (including complete ink sampling records) are indivisible values.
class NoteMergePlan {
  NoteMergePlan({
    required NoteSyncProjection local,
    required NoteSyncProjection remote,
    required NoteSyncProjection? base,
  }) {
    if (local.noteId != remote.noteId ||
        (base != null && base.noteId != local.noteId)) {
      throw ArgumentError('合并版本必须属于同一本笔记');
    }
    _local = local.toSnapshot();
    final incoming = remote.toSnapshot();
    _remoteFolders = incoming.folders;
    _base = base?.toSnapshot().notebooks.single;
    _assets.addAll(_local.assets);
    _bytes.addAll(_local.assetBytes);
    final remappedAssets = <String, String>{};
    for (final entry in incoming.assets.entries) {
      final id = entry.key;
      var nextId = id;
      if (_assets.containsKey(id) &&
          (!_equal(_assets[id]!.toJson(), entry.value.toJson()) ||
              !_equal(_bytes[id], incoming.assetBytes[id]))) {
        nextId = newId('asset');
        remappedAssets[id] = nextId;
      }
      _assets[nextId] = AssetRecord.fromJson({
        ...entry.value.toJson(),
        'id': nextId,
      });
      _bytes[nextId] = incoming.assetBytes[id]!;
    }
    final remoteNote = incoming.notebooks.single;
    _remote = remoteNote.copyWith(
      pages: [
        for (final page in remoteNote.pages)
          NotePage.fromJson({
            ...page.toJson(),
            'background': {
              ...page.background.toJson(),
              if (remappedAssets.containsKey(page.background.assetId))
                'assetId': remappedAssets[page.background.assetId],
            },
            'objects': [
              for (final object in page.objects)
                {
                  ...object.toJson(),
                  if (remappedAssets.containsKey(object.assetId))
                    'assetId': remappedAssets[object.assetId],
                },
            ],
          }),
      ],
    );
    final localNote = _local.notebooks.single;
    final lmeta = _metadata(localNote), rmeta = _metadata(_remote);
    final bmeta = _base == null ? null : _metadata(_base);
    for (final key in {...lmeta.keys, ...rmeta.keys}) {
      if (const {'id', 'createdAt', 'updatedAt'}.contains(key)) {
        continue;
      }
      // Trashing is reversible. Even a choice to keep the note in the trash
      // retains independent edits, so restoring it later won't lose the ink.
      if (key == 'deletedAt' &&
          localNote.deletedAt != null &&
          _remote.deletedAt != null) {
        _metadataValues[key] = _Value.fixed(
          localNote.deletedAt!.isAfter(_remote.deletedAt!)
              ? lmeta[key]
              : rmeta[key],
        );
        continue;
      }
      _metadataValues[key] = _value(
        'metadata/$key',
        _metadataLabel(key),
        lmeta[key],
        rmeta[key],
        bmeta?[key],
        hasBase: bmeta != null,
        forceConflict: key == 'deletedAt' && lmeta[key] != rmeta[key],
        localSummary: _locationSummary(key, localNote, _local.folders),
        remoteSummary: _locationSummary(key, _remote, _remoteFolders),
      );
    }
    final lp = localPages;
    final rp = remotePages;
    final bp = {for (final page in _base?.pages ?? <NotePage>[]) page.id: page};
    for (final id in {...lp.keys, ...rp.keys}) {
      final l = lp[id], r = rp[id], b = bp[id];
      final number =
          (l == null ? _remote.pages : localNote.pages).indexWhere(
            (page) => page.id == id,
          ) +
          1;
      final label = '第 $number 页';
      final removedOnOneSide = l == null || r == null;
      if (removedOnOneSide) {
        // Chapter references are edits too: deleting an unchanged page must not
        // silently discard a newly added outline entry on the other branch.
        final chapterEdit =
            b != null &&
            !_equal(
              _chaptersFor(l == null ? _remote : localNote, id),
              _chaptersFor(_base!, id),
            );
        _pages[id] = _value(
          'page/$id',
          '$label（含页面目录）',
          l?.toJson(),
          r?.toJson(),
          b?.toJson(),
          hasBase: _base != null,
          localPage: l,
          remotePage: r,
          pageId: id,
          forceConflict: chapterEdit,
        );
      } else {
        final lm = l.toJson()..remove('objects');
        final rm = r.toJson()..remove('objects');
        final bm = b?.toJson()?..remove('objects');
        // Metadata is a small unit; object bodies are merged separately below.
        _pages[id] = _value(
          'page/$id',
          '$label纸张与标记',
          lm,
          rm,
          bm,
          hasBase: _base != null,
          localPage: l,
          remotePage: r,
          pageId: id,
          allowBoth: true,
        );
      }
    }
    final lo = _objects(localNote), ro = _objects(_remote);
    final bo = _base == null
        ? <String, Map<String, dynamic>>{}
        : _objects(_base);
    final localObjects = {
      for (final p in lp.values)
        for (final o in p.objects) o.id: o,
    };
    final remoteObjects = {
      for (final p in rp.values)
        for (final o in p.objects) o.id: o,
    };
    final numbers = {
      for (final (i, page) in _remote.pages.indexed) page.id: i + 1,
      for (final (i, page) in localNote.pages.indexed) page.id: i + 1,
    };
    for (final id in {...lo.keys, ...ro.keys}) {
      final l = lo[id], r = ro[id];
      final pageId = (l ?? r)!['pageId'] as String;
      if ((l == null || r == null) &&
          (!lp.containsKey(pageId) || !rp.containsKey(pageId))) {
        // The page decision owns its whole contents. A missing page is not a
        // series of independent deletions, one for every stroke it contained.
        _objectValues[id] = _Value.fixed(l ?? r);
        continue;
      }
      _objectValues[id] = _value(
        'object/$id',
        '第 ${numbers[pageId]} 页',
        l,
        r,
        bo[id],
        hasBase: _base != null,
        pageId: pageId,
        localPage: lp[l?['pageId'] ?? pageId],
        remotePage: rp[r?['pageId'] ?? pageId],
        localObject: localObjects[id],
        remoteObject: remoteObjects[id],
        allowBoth: l != null && r != null,
      );
    }
    _pageOrder = _order(
      'order/pages',
      '页面顺序',
      lp.keys.toList(),
      rp.keys.toList(),
      bp.keys.toList(),
      _base != null,
    );
    for (final id in {...lp.keys, ...rp.keys}) {
      _objectOrders[id] = _order(
        'order/objects/$id',
        '页面对象叠放顺序',
        [for (final o in lp[id]?.objects ?? <NoteObject>[]) o.id],
        [for (final o in rp[id]?.objects ?? <NoteObject>[]) o.id],
        [for (final o in bp[id]?.objects ?? <NoteObject>[]) o.id],
        _base != null,
        pageId: id,
      );
    }
    _conflicts = List.unmodifiable(_conflicts);
  }

  late final LibrarySnapshot _local;
  late final List<NoteFolder> _remoteFolders;
  late final Notebook _remote;
  late final Notebook? _base;
  final _assets = <String, AssetRecord>{};
  final _bytes = <String, Uint8List>{};
  final _metadataValues = <String, _Value>{};
  final _pages = <String, _Value>{};
  final _objectValues = <String, _Value>{};
  final _objectOrders = <String, _Value>{};
  late final _Value _pageOrder;
  List<NoteMergeConflict> _conflicts = [];
  List<NoteMergeConflict> get conflicts => _conflicts;

  bool get hasBase => _base != null;
  bool get localInTrash => _local.notebooks.single.deletedAt != null;
  late final Map<String, NotePage> localPages = Map.unmodifiable({
    for (final page in _local.notebooks.single.pages) page.id: page,
  });
  late final Map<String, NotePage> remotePages = Map.unmodifiable({
    for (final page in _remote.pages) page.id: page,
  });

  /// Includes remapped incoming assets used by conflict-page previews.
  Uint8List? readAsset(String id) => _bytes[id];

  _Value _value(
    String key,
    String label,
    dynamic local,
    dynamic remote,
    dynamic base, {
    required bool hasBase,
    NotePage? localPage,
    NotePage? remotePage,
    String? pageId,
    NoteObject? localObject,
    NoteObject? remoteObject,
    bool allowBoth = false,
    bool forceConflict = false,
    String? localSummary,
    String? remoteSummary,
  }) {
    if (!forceConflict) {
      if (_equal(local, remote)) return _Value.fixed(local);
      if (hasBase && _equal(local, base)) return _Value.fixed(remote);
      if (hasBase && _equal(remote, base)) return _Value.fixed(local);
    }
    _conflicts.add(
      NoteMergeConflict(
        key: key,
        label: label,
        localPage: localPage,
        remotePage: remotePage,
        allowBoth: allowBoth,
        pageId: pageId,
        localObject: localObject,
        remoteObject: remoteObject,
        localSummary:
            localSummary ??
            (local == null && !hasBase ? '本机没有' : _summary(local, localPage)),
        remoteSummary:
            remoteSummary ??
            (remote == null && !hasBase
                ? '对方没有'
                : _summary(remote, remotePage)),
      ),
    );
    return _Value.conflict(key, local, remote);
  }

  _Value _order(
    String key,
    String label,
    List<String> local,
    List<String> remote,
    List<String> base,
    bool hasBase, {
    String? pageId,
  }) {
    final common = local.toSet().intersection(remote.toSet());
    final l = local.where(common.contains).toList();
    final r = remote.where(common.contains).toList();
    final b = base.where(common.contains).toList();
    final selected = _value(
      key,
      label,
      l,
      r,
      b,
      hasBase: hasBase,
      pageId: pageId,
      localPage: localPages[pageId],
      remotePage: remotePages[pageId],
    );
    return _Value.order(selected, local, remote);
  }

  /// A whole-page selection is deliberately stronger than choosing a side
  /// for its conflicts: the user saw that exact page, including its paper,
  /// object order and the absence of any changes unique to the other side.
  NoteSyncProjection resolve(
    Map<String, NoteMergeChoice> individual, {
    Map<String, NoteMergeChoice> wholePages = const {},
  }) {
    final note = preview(individual, wholePages: wholePages);
    final referenced = notebookAssetIds(note);
    return NoteSyncProjection.fromSnapshot(
      LibrarySnapshot(
        notebooks: [note],
        folders: note.folderId == null
            ? const []
            : note.folderId == _local.notebooks.single.folderId
            ? _local.folders
            : _remoteFolders,
        settings: const {},
        assets: {for (final id in referenced) id: _assets[id]!},
        assetBytes: {for (final id in referenced) id: _bytes[id]!},
      ),
    );
  }

  /// The review canvas uses the same contents as the commit without copying
  /// the original file attachments just to inspect a decision.
  Notebook preview(
    Map<String, NoteMergeChoice> individual, {
    Map<String, NoteMergeChoice> wholePages = const {},
  }) {
    final choices = {...individual};
    for (final issue in conflicts) {
      final whole = wholePages[issue.pageId];
      if (whole != null) {
        choices[issue.key] = whole == NoteMergeChoice.both
            ? NoteMergeChoice.local
            : whole;
      }
    }
    for (final conflict in conflicts) {
      final choice = choices[conflict.key];
      if (choice == null) throw StateError('请选择：${conflict.label}');
      if (choice == NoteMergeChoice.both && !conflict.allowBoth) {
        throw ArgumentError('此项不能同时保留：${conflict.label}');
      }
    }
    final localNote = _local.notebooks.single;
    final metadata = _metadata(localNote);
    for (final entry in _metadataValues.entries) {
      metadata[entry.key] = entry.value.resolve(choices);
    }
    // Device clocks and imported snapshots can disagree. Neither timestamp
    // decides whose content wins, and neither requires a manual choice.
    metadata['createdAt'] =
        (localNote.createdAt.isBefore(_remote.createdAt)
                ? localNote.createdAt
                : _remote.createdAt)
            .toIso8601String();
    metadata['updatedAt'] =
        (localNote.updatedAt.isAfter(_remote.updatedAt)
                ? localNote.updatedAt
                : _remote.updatedAt)
            .toIso8601String();
    final pageMetadata = <String, Map<String, dynamic>>{};
    final duplicates = <String, NotePage>{};
    final remotePageIds = <String, String>{};
    final exact = <String, NotePage>{};
    for (final entry in _pages.entries) {
      final id = entry.key;
      final whole = wholePages[id];
      if (whole != null) {
        final page = whole == NoteMergeChoice.remote
            ? remotePages[id]
            : localPages[id];
        if (whole == NoteMergeChoice.both) {
          final other = remotePages[id];
          if (page == null || other == null) {
            throw StateError('只有一版包含此页');
          }
          remotePageIds[id] = newId('page');
          duplicates[id] = other;
        }
        if (page != null) {
          exact[id] = page;
          pageMetadata[id] = page.toJson()..remove('objects');
        }
        continue;
      }
      final value = entry.value.resolve(choices);
      if (value == null) continue;
      pageMetadata[entry.key] = Map<String, dynamic>.from(value as Map)
        ..remove('objects');
      if (entry.value.key != null &&
          choices[entry.value.key] == NoteMergeChoice.both) {
        final page = _remote.pages.firstWhere((p) => p.id == entry.key);
        remotePageIds[page.id] = newId('page');
        duplicates[page.id] = page;
      }
    }
    final objects = <String, List<NoteObject>>{};
    final duplicateOverrides = <String, Map<String, NoteObject>>{};
    for (final value in _objectValues.values) {
      if (value.key == null || choices[value.key] != NoteMergeChoice.both) {
        continue;
      }
      final remote = value.remote as Map;
      final pageId = remote['pageId'] as String;
      if (!pageMetadata.containsKey(pageId)) {
        throw StateError('两版都留需要保留对方对象所在页面');
      }
      remotePageIds.putIfAbsent(pageId, () => newId('page'));
      duplicates.putIfAbsent(
        pageId,
        () => NotePage.fromJson({...pageMetadata[pageId]!, 'objects': []}),
      );
      final object = NoteObject.fromJson(
        Map<String, dynamic>.from(remote['object'] as Map),
      );
      duplicateOverrides.putIfAbsent(pageId, () => {})[object.id] = object;
    }
    final remoteCopies = <String, String>{};
    final remoteGroups = <String, String>{};
    final remoteCrossPages = <String, String>{};
    NoteObject copyObject(NoteObject object) {
      final link = object.link;
      return object.copyWith(
        id: remoteCopies.putIfAbsent(object.id, () => newId('object')),
        groupId: object.groupId == null
            ? null
            : remoteGroups.putIfAbsent(object.groupId!, () => newId('group')),
        crossPageId: object.crossPageId == null
            ? null
            : remoteCrossPages.putIfAbsent(
                object.crossPageId!,
                () => newId('cross'),
              ),
        link:
            link != null &&
                link.noteId == localNote.id &&
                remotePageIds.containsKey(link.pageId)
            ? NoteLink(
                noteId: link.noteId,
                pageId: remotePageIds[link.pageId]!,
                region: link.region,
              )
            : link,
      );
    }

    final reserved = {
      for (final page in exact.values)
        for (final object in page.objects) object.id,
    };
    for (final entry in _objectValues.entries) {
      if (reserved.contains(entry.key)) continue;
      final value = entry.value.resolve(choices);
      if (value != null && pageMetadata.containsKey(value['pageId'])) {
        objects
            .putIfAbsent(value['pageId'] as String, () => [])
            .add(
              NoteObject.fromJson(
                Map<String, dynamic>.from(value['object'] as Map),
              ),
            );
      }
    }
    final pages = <NotePage>[];
    final claimed = <String>{};
    for (final id in (_pageOrder.resolve(choices) as List).cast<String>()) {
      final json = pageMetadata[id];
      if (json == null) continue;
      final list = objects[id] ?? <NoteObject>[];
      final order = (_objectOrders[id]!.resolve(choices) as List)
          .cast<String>();
      final rank = {for (var i = 0; i < order.length; i++) order[i]: i};
      final originalRank = {
        for (var i = 0; i < list.length; i++) list[i].id: i,
      };
      list.sort(
        (a, b) => (rank[a.id] ?? order.length + originalRank[a.id]!).compareTo(
          rank[b.id] ?? order.length + originalRank[b.id]!,
        ),
      );
      final original = exact[id];
      if (original != null) {
        // A moved object can occur in two original pages selected from
        // different branches. Keep both visually but not as the same object.
        final originals = <NoteObject>[];
        for (final object in original.objects) {
          originals.add(claimed.add(object.id) ? object : copyObject(object));
        }
        pages.add(original.copyWith(objects: originals));
        final other = duplicates[id];
        if (other != null) {
          pages.add(
            other.copyWith(
              id: remotePageIds[id],
              objects: [for (final o in other.objects) copyObject(o)],
            ),
          );
        }
        continue;
      }
      pages.add(
        NotePage.fromJson({
          ...json,
          'objects': [for (final o in list) o.toJson()],
        }),
      );
      final duplicate = duplicates[id];
      if (duplicate != null) {
        final overrides =
            duplicateOverrides[id] ?? const <String, NoteObject>{};
        final alternative = <String, NoteObject>{
          for (final object in list) object.id: object,
          ...overrides,
        };
        // The second page owns fresh object/group/cross-page identities, not
        // references into the first editable version. Original media is shared.
        pages.add(
          duplicate.copyWith(
            id: remotePageIds[id],
            objects: [for (final o in alternative.values) copyObject(o)],
          ),
        );
      }
    }
    if (pages.isEmpty) throw StateError('合并后至少需要保留一页');
    // Each editor may independently reserve the same two empty sheets.
    // Only discard redundant trailing reserves, never an explicit blank page
    // or a sheet used as a bookmark, chapter or link destination.
    final linked = <String>{
      for (final page in pages)
        for (final object in page.objects)
          if (object.link?.noteId == localNote.id) object.link!.pageId,
    };
    var tail = pages.length;
    while (tail > 1) {
      final page = pages[tail - 1];
      if (!page.automaticBlank ||
          !page.isBlank ||
          page.bookmarked ||
          page.label.isNotEmpty ||
          linked.contains(page.id) ||
          _chaptersFor(localNote, page.id).isNotEmpty ||
          _chaptersFor(_remote, page.id).isNotEmpty) {
        break;
      }
      tail--;
    }
    if (pages.length > tail + 2) pages.removeRange(tail + 2, pages.length);
    metadata['pageIds'] = [for (final p in pages) p.id];
    // Parsing also rejects a chosen outline whose destination page was deleted.
    return Notebook.fromMetadata(metadata, pages);
  }
}

class _Value {
  _Value.fixed(this.local) : key = null, remote = null, order = null;
  _Value.conflict(this.key, this.local, this.remote) : order = null;
  _Value.order(_Value selected, this.local, this.remote)
    : key = null,
      order = selected;
  final String? key;
  final dynamic local, remote;
  final _Value? order;

  dynamic resolve(Map<String, NoteMergeChoice> choices) {
    if (order != null) {
      // Preserve the chosen common order and each branch's own runs. Break
      // ties at the same anchor by stable ID, independent of who received.
      final common = (order!.resolve(choices) as List).cast<String>();
      final anchors = common.toSet();
      final runs = <String?, List<List<String>>>{};
      for (final source in [local as List<String>, remote as List<String>]) {
        String? anchor;
        List<String>? run;
        for (final id in source) {
          if (anchors.contains(id)) {
            anchor = id;
            run = null;
          } else {
            if (run == null) {
              run = <String>[];
              (runs[anchor] ??= []).add(run);
            }
            run.add(id);
          }
        }
      }
      for (final pair in runs.values) {
        if (pair.length > 1) pair.sort((a, b) => a.first.compareTo(b.first));
      }
      return <String>[
        for (final run in runs[null] ?? const <List<String>>[]) ...run,
        for (final id in common) ...[
          id,
          for (final run in runs[id] ?? const <List<String>>[]) ...run,
        ],
      ];
    }
    return key != null && choices[key] == NoteMergeChoice.remote
        ? remote
        : local;
  }
}

Map<String, dynamic> _metadata(Notebook note) => note.toJson()..remove('pages');

Map<String, Map<String, dynamic>> _objects(Notebook note) => {
  for (final page in note.pages)
    for (final object in page.objects)
      object.id: {'pageId': page.id, 'object': object.toJson()},
};

List<Object> _chaptersFor(Notebook note, String id) {
  final result = <Object>[];
  void visit(List<NoteChapter> chapters) {
    for (final chapter in chapters) {
      if (chapter.pageId == id) result.add(chapter.toJson());
      visit(chapter.children);
    }
  }

  visit(note.chapters);
  return result;
}

bool _equal(dynamic a, dynamic b) {
  if (identical(a, b)) return true;
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_equal(a[i], b[i])) return false;
    }
    return true;
  }
  if (a is Map && b is Map) {
    return a.length == b.length &&
        a.keys.every((key) => b.containsKey(key) && _equal(a[key], b[key]));
  }
  return a == b;
}

String _summary(dynamic value, NotePage? page) {
  if (value == null) return '已删除';
  if (value is Map && value['object'] is Map) {
    final object = value['object'] as Map;
    if (object['type'] == 'text') return _summary(object['text'], null);
    if (object['type'] == 'ink') {
      return '笔迹';
    }
    if (object['type'] == 'image') return '图片';
    if (object['type'] == 'shape') return '图形';
  }
  if (page != null) {
    return '${page.label.isEmpty ? '页面' : page.label} · ${page.objects.length} 个对象';
  }
  if (value is List) return '${value.length} 项';
  if (value is Map) return '已设置（${value.length} 项）';
  if (value is bool) return value ? '开启' : '关闭';
  final text = value.toString();
  return text.isEmpty
      ? '空白'
      : text.length > 100
      ? '${text.substring(0, 100)}…'
      : text;
}

String? _locationSummary(String key, Notebook note, List<NoteFolder> folders) {
  if (key == 'deletedAt') return note.deletedAt == null ? '保留笔记' : '移入回收站';
  if (key != 'folderId') return null;
  if (note.folderId == null) return '主文件夹';
  final names = <String>[];
  var id = note.folderId;
  while (id != null) {
    final folder = folders.firstWhere((f) => f.id == id);
    names.add(folder.name);
    id = folder.parentId;
  }
  return names.reversed.join(' / ');
}

String _metadataLabel(String key) =>
    const {
      'folderId': '存放位置',
      'deletedAt': '是否保留笔记',
      'title': '笔记名称',
      'chapters': '章节目录',
      'pinned': '置顶',
      'favorite': '收藏',
      'newPageStyle': '新页纸张',
      'kind': '笔记类型',
      'scratchpadMode': '草稿模式',
    }[key] ??
    '笔记属性：$key';
