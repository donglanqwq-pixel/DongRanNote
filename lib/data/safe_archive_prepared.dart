part of 'safe_archive.dart';

/// A damaged derived entry can be discarded and rebuilt from the saved model.
/// Source-model validation errors deliberately remain ordinary FormatExceptions.
class InvalidPreparedNotebookExportEntry extends FormatException {
  const InvalidPreparedNotebookExportEntry() : super('笔记导出缓存损坏或版本不受支持');
}

/// Only the preparation/parser below can create this validated immutable entry.
/// This is a local derived-cache format, not an import/exchange format.
class PreparedNotebookExportEntry {
  PreparedNotebookExportEntry._({
    required this.id,
    required this.folderId,
    required Set<String> ids,
    required Set<String> assetIds,
    required this.pointCount,
    required this._peakPagePoints,
    required Uint8List json,
    required this.digest,
  }) : ids = Set.unmodifiable(ids),
       assetIds = Set.unmodifiable(assetIds),
       _json = json.asUnmodifiableView();
  final String id;
  final String? folderId;
  final Set<String> ids, assetIds;
  final int pointCount;
  final int _peakPagePoints;
  final String digest;
  final Uint8List _json;
}

/// Optional [maxBytes] bounds the complete derived envelope, not live exports.
/// Exceeding that budget returns null just like an interrupted preparation.
Future<Uint8List?> prepareNotebookExportEntry(
  Notebook note, {
  required bool Function() shouldContinue,
  int? maxBytes,
}) async {
  if (!shouldContinue()) return null;
  final Uint8List? result;
  // Sending a hydrated notebook to compute synchronously copies its entire
  // object graph before the worker can start (hundreds of thousands of points).
  // Idle work must stay interruptible even on a native UI isolate.
  if (kIsWeb || inIdlePageWork) {
    result = await _prepareNotebookEntry(
      note,
      shouldContinue,
      maxBytes: maxBytes,
    );
  } else {
    result = await compute(_prepareNotebookWorker, (
      note: note,
      maxBytes: maxBytes,
    ), debugLabel: 'notes.archive.prepare');
  }
  return shouldContinue() ? result : null;
}

Future<Uint8List?> _prepareNotebookWorker(
  ({Notebook note, int? maxBytes}) task,
) => _prepareNotebookEntry(task.note, () => true, maxBytes: task.maxBytes);

class _PreparedNotebookBudgetExceeded implements Exception {
  const _PreparedNotebookBudgetExceeded();
}

Future<Uint8List?> _prepareNotebookEntry(
  Notebook note,
  bool Function() shouldContinue, {
  int? maxBytes,
}) async {
  final PreparedNotebookExportEntry? entry;
  try {
    entry = await _prepareNotebookForAssembly(
      note,
      shouldContinue,
      // The envelope always needs its magic, header length and digest too.
      maxBodyBytes: maxBytes == null ? null : maxBytes - 40,
    );
  } on _PreparedNotebookBudgetExceeded {
    return null;
  }
  if (entry == null) return null;
  const codec = SafeArchiveCodec();
  final json = entry._json;
  final header = encodeJson({
    'version': 1,
    'id': entry.id,
    'folderId': entry.folderId,
    'ids': entry.ids.toList(),
    'assetIds': entry.assetIds.toList(),
    'pointCount': entry.pointCount,
    'peakPagePoints': entry._peakPagePoints,
    'size': json.length,
    'sha256': entry.digest,
  });
  final length = 8 + header.length + json.length + 32;
  if (maxBytes != null && length > maxBytes) return null;
  final bytes = Uint8List(length);
  bytes.setAll(0, const [68, 78, 69, 49]); // DNE1
  ByteData.sublistView(bytes).setUint32(4, header.length, Endian.little);
  bytes.setAll(8, header);
  bytes.setAll(8 + header.length, json);
  final envelope = Uint8List.sublistView(bytes, 0, bytes.length - 32);
  final envelopeDigest = await codec._digestWeb(envelope);
  bytes.setAll(envelope.length, [
    for (var i = 0; i < envelopeDigest.length; i += 2)
      int.parse(envelopeDigest.substring(i, i + 2), radix: 16),
  ]);
  return shouldContinue() ? bytes : null;
}

/// Build the same entry directly, without a derived-cache envelope.
Future<PreparedNotebookExportEntry> prepareLiveNotebookExportEntry(
  Notebook note,
) async => (await _prepareNotebookForAssembly(note, () => true))!;

Future<PreparedNotebookExportEntry?> _prepareNotebookForAssembly(
  Notebook note,
  bool Function() shouldContinue, {
  int? maxBodyBytes,
}) async {
  const codec = SafeArchiveCodec();
  final body = await _encodeNotebookArchiveBody(
    codec,
    note,
    shouldContinue,
    collectIndex: true,
    maxBodyBytes: maxBodyBytes,
  );
  if (body == null) return null;
  final digest = await codec._digestWeb(body.bytes);
  if (!shouldContinue()) return null;
  return PreparedNotebookExportEntry._(
    id: note.id,
    folderId: note.folderId,
    ids: body.ids,
    assetIds: body.assetIds,
    pointCount: body.pointCount,
    peakPagePoints: body.peakPagePoints,
    json: body.bytes,
    digest: digest,
  );
}

typedef _NotebookArchiveBody = ({
  Uint8List bytes,
  Set<String> ids,
  Set<String> assetIds,
  int pointCount,
  int peakPagePoints,
});

/// The foreground path has already validated the whole snapshot. The cached
/// preparation path validates and collects its own index for later assembly.
Future<_NotebookArchiveBody?> _encodeNotebookArchiveBody(
  SafeArchiveCodec codec,
  Notebook note,
  bool Function() shouldContinue, {
  required bool collectIndex,
  int? maxBodyBytes,
}) async {
  // Fixed slabs avoid retaining thousands of tiny encoded field names,
  // punctuation strings and byte arrays until the last point of the notebook.
  const slabSize = 64 * 1024;
  final slabs = <Uint8List>[];
  var used = slabSize, length = 0;
  final encoder = JsonUtf8Encoder();
  void append(List<int> source, [int start = 0, int? stop]) {
    final end = stop ?? source.length;
    length += end - start;
    if (length > codec.limits.maxEntryBytes) {
      throw const FormatException('笔记导出超过安全大小限制');
    }
    if (maxBodyBytes != null && length > maxBodyBytes) {
      throw const _PreparedNotebookBudgetExceeded();
    }
    while (start < end) {
      if (used == slabSize) {
        slabs.add(Uint8List(slabSize));
        used = 0;
      }
      final count = (end - start).clamp(0, slabSize - used);
      slabs.last.setRange(used, used + count, source, start);
      start += count;
      used += count;
    }
  }

  final ids = <String>{};
  final assets = <String>{};
  var points = 0;
  var peakPagePoints = 0;
  void claim(String id, {bool object = false}) {
    codec._validateId(id, object: object);
    if (!ids.add(id)) throw const FormatException('包含重复文档、页面或对象 ID');
  }

  void asset(String? id) {
    if (id == null) return;
    codec._validateId(id);
    assets.add(id);
  }

  final watch = Stopwatch()..start();
  final sliceUs = collectIndex ? 2000 : 4000;
  Future<bool> pause() async {
    await yieldPageWork();
    watch.reset();
    return shouldContinue();
  }

  bool sliceExpired() => watch.elapsedMicroseconds >= sliceUs;

  final metadata = note.toJsonFields();
  if (collectIndex) {
    claim(note.id);
    if (note.folderId != null) codec._validateId(note.folderId!);
    // Validate metadata without traversing or serializing any ink samples.
    note.validateMetadata();
  }
  final header = encoder.convert(metadata);
  append(header, 0, header.length - 1);
  append(utf8.encode(',"pages":['));
  for (var pi = 0; pi < note.pages.length; pi++) {
    if (!shouldContinue() || (sliceExpired() && !await pause())) return null;
    final page = note.pages[pi];
    var pagePoints = 0;
    if (collectIndex) {
      claim(page.id);
      NotePage.fromStorageFields(
        page.toJsonFields(),
        const [],
        metadataOnly: true,
      );
      if (page.background.kind.hasSource && page.background.assetId == null) {
        throw const FormatException('底稿缺少原始资源');
      }
      asset(page.background.assetId);
    }
    void index(NoteObject object, Map<String, dynamic> json) {
      claim(object.id, object: true);
      if (object.groupId != null) codec._validateId(object.groupId!);
      if (object.type == ObjectType.image && object.assetId == null) {
        throw const FormatException('图片对象缺少资源');
      }
      asset(object.assetId);
      pagePoints += object.points.length;
      points += object.points.length;
      codec.limits._checkInk(pagePoints, points);
      NoteObject.fromJson(json);
    }

    if (pi != 0) append(const [44]);
    for (final chunk in pageJsonChunks(
      page,
      validateAndIndex: collectIndex ? index : null,
    )) {
      if (!shouldContinue() || (sliceExpired() && !await pause())) return null;
      append(chunk);
    }
    if (pagePoints > peakPagePoints) peakPagePoints = pagePoints;
  }
  append(utf8.encode(']}'));
  final json = Uint8List(length);
  for (var i = 0; i < slabs.length; i++) {
    if (!shouldContinue() || (sliceExpired() && !await pause())) return null;
    final start = i * slabSize;
    json.setRange(start, (start + slabSize).clamp(0, length), slabs[i]);
  }
  return (
    bytes: json,
    ids: ids,
    assetIds: assets,
    pointCount: points,
    peakPagePoints: peakPagePoints,
  );
}

Future<PreparedNotebookExportEntry> parsePreparedNotebookExportEntry(
  Uint8List bytes,
) async {
  // Own the bytes before awaiting; callers cannot mutate a validated entry.
  final owned = Uint8List.fromList(bytes);
  if (!kIsWeb && owned.length >= 64 * 1024) {
    return compute(
      _parsePreparedNotebookEntry,
      owned,
      debugLabel: 'notes.archive.readPrepared',
    );
  }
  return _parsePreparedNotebookEntry(owned);
}

Future<PreparedNotebookExportEntry> _parsePreparedNotebookEntry(
  Uint8List bytes,
) async {
  try {
    const codec = SafeArchiveCodec();
    if (bytes.length < 42 ||
        bytes.length > codec.limits.maxEntryBytes * 2 + 40 ||
        bytes[0] != 68 ||
        bytes[1] != 78 ||
        bytes[2] != 69 ||
        bytes[3] != 49) {
      throw const InvalidPreparedNotebookExportEntry();
    }
    final headerLength = ByteData.sublistView(bytes)
        .getUint32(4, Endian.little);
    final end = bytes.length - 32;
    if (headerLength > codec.limits.maxEntryBytes || 8 + headerLength >= end) {
      throw const InvalidPreparedNotebookExportEntry();
    }
    final digest = await codec._digestWeb(Uint8List.sublistView(bytes, 0, end));
    final expected = bytes
        .skip(end)
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    if (digest != expected) throw const InvalidPreparedNotebookExportEntry();
    final header = decodeJsonMap(
      Uint8List.sublistView(bytes, 8, 8 + headerLength),
    );
    final json = Uint8List.sublistView(bytes, 8 + headerLength, end);
    final id = header['id'] as String;
    final folderId = header['folderId'] as String?;
    codec._validateId(id);
    if (folderId != null) codec._validateId(folderId);
    Set<String> readIds(String key) {
      final list = (header[key] as List).cast<String>();
      final result = list.toSet();
      if (result.length != list.length) {
        throw const InvalidPreparedNotebookExportEntry();
      }
      // Only the combined in-document index contains object IDs. The
      // notebook ID above and every asset ID remain path-safe.
      for (final id in result) {
        codec._validateId(id, object: key == 'ids');
      }
      return result;
    }

    final ids = readIds('ids');
    final assets = readIds('assetIds');
    final points = header['pointCount'] as int;
    // Older derived entries capped the entire notebook at one page's limit.
    final peak = header['peakPagePoints'] as int? ?? points;
    final jsonDigest = header['sha256'] as String;
    if (header['version'] != 1 ||
        header['size'] != json.length ||
        json.length > codec.limits.maxEntryBytes ||
        !ids.contains(id) ||
        ids.length < 2 ||
        points < 0 ||
        points > codec.limits._maxDecodedPoints ||
        peak < 0 ||
        peak > points ||
        peak > codec.limits.maxInkPoints ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(jsonDigest)) {
      throw const InvalidPreparedNotebookExportEntry();
    }
    return PreparedNotebookExportEntry._(
      id: id,
      folderId: folderId,
      ids: ids,
      assetIds: assets,
      pointCount: points,
      peakPagePoints: peak,
      json: json,
      digest: jsonDigest,
    );
  } catch (_) {
    throw const InvalidPreparedNotebookExportEntry();
  }
}

Future<Uint8List> assemblePreparedBackup({
  required List<PreparedNotebookExportEntry> notebooks,
  required List<NoteFolder> folders,
  required Map<String, dynamic> settings,
  required Map<String, AssetRecord> assets,
  required Map<String, Uint8List> assetBytes,
  required Map<String, String> recent,
  ArchiveLimits limits = const ArchiveLimits(),
  List<Notebook> live = const [],
  List<String>? order,
}) => _encodeAsync(
  _ArchivePayload(
    LibrarySnapshot(
      notebooks: live,
      folders: folders,
      settings: settings,
      assets: assets,
      assetBytes: assetBytes,
      recent: recent,
    ),
    true,
    limits,
    prepared: notebooks,
    order: order,
  ),
);
