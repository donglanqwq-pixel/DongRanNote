import 'dart:convert';
import 'dart:typed_data';

import '../core/models.dart';
import '../core/adaptive_eraser.dart';

const Object _unset = Object();

/// Directory metadata, deliberately distinct from a saveable notebook.
class NotebookCatalogEntry {
  factory NotebookCatalogEntry(
    Map<String, dynamic> metadata,
    int visiblePageCount,
  ) {
    final pageIds = List<String>.unmodifiable(
      (metadata['pageIds'] as List).cast<String>(),
    );
    return NotebookCatalogEntry._(
      metadata,
      visiblePageCount,
      pageIds,
      pageIds.toSet(),
    );
  }

  NotebookCatalogEntry._(
    Map<String, dynamic> metadata,
    this.visiblePageCount,
    this.pageIds,
    Set<String> uniquePageIds,
  ) : id = metadata['id'] as String,
      title = metadata['title'] as String,
      kind = metadata.containsKey('kind')
          ? NotebookKind.parse(metadata['kind'])
          : NotebookKind.note,
      scratchpadMode = metadata['scratchpadMode'] as bool? ?? false,
      folderId = metadata['folderId'] as String?,
      createdAt = DateTime.parse(metadata['createdAt'] as String).toUtc(),
      updatedAt = DateTime.parse(metadata['updatedAt'] as String).toUtc(),
      deletedAt = metadata['deletedAt'] == null
          ? null
          : DateTime.parse(metadata['deletedAt'] as String).toUtc(),
      pinned = metadata['pinned'] as bool? ?? false,
      favorite = metadata['favorite'] as bool? ?? false,
      newPageStyle = metadata['newPageStyle'] == null
          ? null
          : PaperStyle.fromJson(
              Map<String, dynamic>.from(metadata['newPageStyle'] as Map),
            ),
      chaptersCleared = (metadata['chapters'] as List?)?.isEmpty == true,
      chapters = NoteChapter.parseList(metadata['chapters'], uniquePageIds) {
    if (pageIds.isEmpty ||
        uniquePageIds.length != pageIds.length ||
        visiblePageCount < 0 ||
        visiblePageCount > pageIds.length ||
        (metadata['schemaVersion'] ?? 1) != documentSchemaVersion) {
      throw const FormatException('笔记目录元数据无效');
    }
  }
  final String id, title;
  final NotebookKind kind;
  final bool scratchpadMode;
  final String? folderId;
  final DateTime createdAt, updatedAt;
  final DateTime? deletedAt;
  final bool pinned, favorite;
  final PaperStyle? newPageStyle;
  final List<String> pageIds;
  final List<NoteChapter> chapters;
  final bool chaptersCleared;
  final int visiblePageCount;

  Map<String, dynamic> toMetadata() => {
    'schemaVersion': documentSchemaVersion,
    if (kind != NotebookKind.note) 'kind': kind.name,
    if (scratchpadMode) 'scratchpadMode': true,
    'id': id,
    'title': title,
    'folderId': folderId,
    'createdAt': createdAt.toIso8601String(),
    'updatedAt': updatedAt.toIso8601String(),
    'deletedAt': deletedAt?.toIso8601String(),
    'pinned': pinned,
    'favorite': favorite,
    if (newPageStyle != null) 'newPageStyle': newPageStyle!.toJson(),
    'pageIds': pageIds,
    if (chapters.isNotEmpty || chaptersCleared)
      'chapters': chapters.map((c) => c.toJson()).toList(),
    'visiblePageCount': visiblePageCount,
  };
  NotebookCatalogEntry copyWith({
    String? title,
    NotebookKind? kind,
    bool? scratchpadMode,
    Object? folderId = _unset,
    DateTime? updatedAt,
    bool? pinned,
    bool? favorite,
    Object? deletedAt = _unset,
  }) => NotebookCatalogEntry._copy(
    this,
    title: title,
    kind: kind,
    scratchpadMode: scratchpadMode,
    folderId: folderId,
    updatedAt: updatedAt,
    pinned: pinned,
    favorite: favorite,
    deletedAt: deletedAt,
  );

  // Metadata edits can share the already validated immutable page and chapter
  // lists instead of serializing and reparsing the entire outline.
  NotebookCatalogEntry._copy(
    NotebookCatalogEntry source, {
    String? title,
    NotebookKind? kind,
    bool? scratchpadMode,
    Object? folderId = _unset,
    DateTime? updatedAt,
    bool? pinned,
    bool? favorite,
    Object? deletedAt = _unset,
  }) : id = source.id,
       title = title ?? source.title,
       kind = kind ?? source.kind,
       scratchpadMode = scratchpadMode ?? source.scratchpadMode,
       folderId = identical(folderId, _unset)
           ? source.folderId
           : folderId as String?,
       createdAt = source.createdAt,
       updatedAt = updatedAt?.toUtc() ?? source.updatedAt,
       deletedAt = identical(deletedAt, _unset)
           ? source.deletedAt
           : (deletedAt as DateTime?)?.toUtc(),
       pinned = pinned ?? source.pinned,
       favorite = favorite ?? source.favorite,
       newPageStyle = source.newPageStyle,
       pageIds = source.pageIds,
       chapters = source.chapters,
       chaptersCleared = source.chaptersCleared,
       visiblePageCount = source.visiblePageCount;
}

class NoteFolder {
  const NoteFolder({
    required this.id,
    required this.name,
    this.parentId,
    this.deletedAt,
    this.createdAt,
    this.color = 0xff716b78,
  });
  final String id, name;
  final String? parentId;
  final DateTime? deletedAt, createdAt;
  final int color;
  NoteFolder copyWith({
    String? id,
    String? name,
    Object? parentId = _unset,
    Object? deletedAt = _unset,
    DateTime? createdAt,
    int? color,
  }) => NoteFolder(
    id: id ?? this.id,
    name: name ?? this.name,
    parentId: identical(parentId, _unset) ? this.parentId : parentId as String?,
    deletedAt: identical(deletedAt, _unset)
        ? this.deletedAt
        : deletedAt as DateTime?,
    createdAt: createdAt ?? this.createdAt,
    color: color ?? this.color,
  );
  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'parentId': parentId,
    'deletedAt': deletedAt?.toIso8601String(),
    'createdAt': createdAt?.toIso8601String(),
    'color': color,
  };
  factory NoteFolder.fromJson(Map<String, dynamic> j) => NoteFolder(
    id: j['id'] as String,
    name: j['name'] as String,
    parentId: j['parentId'] as String?,
    deletedAt: j['deletedAt'] == null
        ? null
        : DateTime.parse(j['deletedAt'] as String),
    createdAt: j['createdAt'] == null
        ? null
        : DateTime.parse(j['createdAt'] as String),
    color: j['color'] as int? ?? 0xff716b78,
  );
}

class AssetRecord {
  const AssetRecord({
    required this.id,
    required this.filename,
    required this.mimeType,
    required this.size,
    required this.sha256,
  });
  final String id, filename, mimeType, sha256;
  final int size;
  Map<String, dynamic> toJson() => {
    'id': id,
    'filename': filename,
    'mimeType': mimeType,
    'size': size,
    'sha256': sha256,
  };
  factory AssetRecord.fromJson(Map<String, dynamic> j) => AssetRecord(
    id: j['id'] as String,
    filename: j['filename'] as String,
    mimeType: j['mimeType'] as String,
    size: j['size'] as int,
    sha256: j['sha256'] as String,
  );
}

class LibrarySnapshot {
  LibrarySnapshot({
    required this.notebooks,
    required this.folders,
    required this.settings,
    required this.assets,
    required this.assetBytes,
    this.recent = const {},
  });
  final List<Notebook> notebooks;
  final List<NoteFolder> folders;
  final Map<String, dynamic> settings;
  final Map<String, AssetRecord> assets;
  final Map<String, Uint8List> assetBytes;
  final Map<String, String> recent;
}

class BackupSummary {
  const BackupSummary({
    required this.noteCount,
    required this.pageCount,
    required this.folderCount,
    required this.assetCount,
    required this.totalBytes,
    required this.createdAt,
    required this.kind,
  });
  final int noteCount, pageCount, folderCount, assetCount, totalBytes;
  final DateTime createdAt;
  final String kind;
}

Uint8List encodeJson(Object value) =>
    Uint8List.fromList(utf8.encode(jsonEncode(value)));
Map<String, dynamic> decodeJsonMap(List<int> bytes) =>
    (jsonDecode(utf8.decode(bytes)) as Map).cast<String, dynamic>();

/// Preferences can include nested preset maps/lists. Exposing a shallow map
/// view would let a caller change durable state without any commit or event.
Map<String, dynamic> immutableSettings(Map<String, dynamic> settings) {
  validateSettings(settings);
  Object? freeze(Object? value) {
    if (value is Map) {
      return Map<String, dynamic>.unmodifiable({
        for (final entry in value.entries)
          entry.key as String: freeze(entry.value),
      });
    }
    if (value is List) return List<dynamic>.unmodifiable(value.map(freeze));
    return value;
  }

  return freeze(settings)! as Map<String, dynamic>;
}

Set<String> notebookAssetIds(Notebook notebook) => {
  for (final page in notebook.pages) ...{
    if (page.background.assetId != null) page.background.assetId!,
    for (final object in page.objects)
      if (object.assetId != null) object.assetId!,
  },
};

const libraryBackgroundSettingKey = 'libraryBackgroundAssetId';
const editorWindowBackgroundSettingKey = 'editorWindowBackgroundAssetId';
const backgroundSettingKeys = [
  libraryBackgroundSettingKey,
  editorWindowBackgroundSettingKey,
];

Set<String> settingsAssetIds(Map<String, dynamic> settings) => {
  for (final key in backgroundSettingKeys)
    if (settings[key] case final String id) id,
};

class IntegrityReport {
  const IntegrityReport({
    required this.checkedNotes,
    required this.checkedAssets,
    required this.errors,
  });
  final int checkedNotes, checkedAssets;
  final List<String> errors;
  bool get isValid => errors.isEmpty;
}

/// Reject malformed known settings before they can reach typed UI controls.
/// Unknown JSON keys are retained for forward-compatible optional preferences.
void validateSettings(Map<String, dynamic> settings) {
  for (final key in backgroundSettingKeys) {
    final background = settings[key];
    if (background != null &&
        (background is! String ||
            background.isEmpty ||
            background.length > 160 ||
            !RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(background))) {
      throw const FormatException('背景资源标识无效');
    }
  }
  if (settings.containsKey('defaultPaperStyle')) {
    final style = settings['defaultPaperStyle'];
    if (style is! Map) throw const FormatException('默认纸张必须是对象');
    PaperStyle.fromJson(Map<String, dynamic>.from(style));
  }
  const booleans = {
    'twoFingerUndo',
    'threeFingerRedo',
    'pencilDoubleTap',
    'shapeAssist',
    'adaptiveEraser',
    'objectSnap',
    'smartErase',
    'angleSnap',
    'leftHanded',
  };
  for (final key in booleans) {
    if (settings.containsKey(key) && settings[key] is! bool) {
      throw FormatException('设置 $key 必须是布尔值');
    }
  }
  const choices = <String, Set<String>>{
    'fingerTool': {'pen', 'eraser', 'lasso', 'move', 'magnifier', 'disabled'},
    'pencilTool': {'pen', 'eraser', 'lasso', 'move', 'magnifier', 'disabled'},
    'eraserMode': {'partial', 'whole'},
    'scribbleSensitivity': {'conservative', 'standard', 'sensitive'},
    'toolbarDock': {'top', 'bottom', 'left', 'right'},
    'theme': {'system', 'light', 'dark'},
  };
  for (final entry in choices.entries) {
    if (settings.containsKey(entry.key) &&
        !entry.value.contains(settings[entry.key])) {
      throw FormatException('设置 ${entry.key} 的取值不受支持');
    }
  }
  const discrete = <String, Set<int>>{
    'eraserTimeout': {400, 600, 900, 1200},
    'snapStep': {15, 30, 45, 90},
  };
  for (final entry in discrete.entries) {
    final value = settings[entry.key];
    if (settings.containsKey(entry.key) &&
        (value is! int || !entry.value.contains(value))) {
      throw FormatException('设置 ${entry.key} 的数值不受支持');
    }
  }
  if (settings.containsKey('eraserMaxMultiplier') &&
      !eraserMaxMultipliers.contains(settings['eraserMaxMultiplier'])) {
    throw const FormatException('涂擦放大倍率无效');
  }
  if (settings.containsKey('eraserRadius')) {
    final radius = settings['eraserRadius'];
    if (radius is! num || !radius.isFinite || radius < .1 || radius > 200) {
      throw const FormatException('橡皮擦半径必须在 0.1–200 之间');
    }
  }
  void brush(Object? value) {
    if (value is! Map) throw const FormatException('笔刷预设必须是对象');
    final map = value.cast<String, dynamic>();
    final preset = BrushPreset.fromJson(map);
    for (final key in ['width', 'opacity']) {
      if (map.containsKey(key) &&
          (map[key] is! num || !(map[key] as num).isFinite)) {
        throw const FormatException('笔刷参数必须为有限数值');
      }
    }
    if (map['width'] is num &&
            ((map['width'] as num) < .1 || (map['width'] as num) > 150) ||
        map['opacity'] is num &&
            ((map['opacity'] as num) < 0 || (map['opacity'] as num) > 1) ||
        preset.color < 0 ||
        preset.color > 0xffffffff) {
      throw const FormatException('笔刷参数超出支持范围');
    }
    if (map.containsKey('name') && map['name'] is! String) {
      throw const FormatException('笔刷名称无效');
    }
  }

  if (settings.containsKey('recentBrushColors')) {
    final colors = settings['recentBrushColors'];
    if (colors is! List ||
        colors.length > 16 ||
        colors.any(
          (value) => value is! int || value < 0 || value > 0xffffffff,
        )) {
      throw const FormatException('最近笔色列表无效或过长');
    }
  }

  if (settings.containsKey('currentBrush')) brush(settings['currentBrush']);
  for (final key in ['brushPresets', 'pinnedBrushes']) {
    if (!settings.containsKey(key)) continue;
    final presets = settings[key];
    if (presets is! List || presets.length > 64) {
      throw const FormatException('笔刷预设列表无效或过长');
    }
    for (final preset in presets) {
      brush(preset);
    }
  }
  void jsonValue(Object? value, int depth) {
    if (depth > 24) throw const FormatException('设置嵌套过深');
    if (value == null || value is bool) return;
    if (value is num) {
      if (!value.isFinite) throw const FormatException('设置含非法数值');
      return;
    }
    if (value is String) {
      if (value.length > 16384) throw const FormatException('设置文本过长');
      return;
    }
    if (value is List) {
      if (value.length > 1000) throw const FormatException('设置列表过长');
      for (final item in value) {
        jsonValue(item, depth + 1);
      }
      return;
    }
    if (value is Map) {
      if (value.length > 1000) throw const FormatException('设置对象过大');
      for (final entry in value.entries) {
        if (entry.key is! String || (entry.key as String).length > 256) {
          throw const FormatException('设置键名无效');
        }
        jsonValue(entry.value, depth + 1);
      }
      return;
    }
    throw const FormatException('设置包含非 JSON 数据');
  }

  jsonValue(settings, 0);
  if (encodeJson(settings).length > 2 * 1024 * 1024) {
    throw const FormatException('设置超过 2 MiB 限制');
  }
}
