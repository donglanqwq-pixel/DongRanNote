import 'dart:collection';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/painting.dart';

import '../core/models.dart';
import '../platform/system_ocr.dart';
import 'derived_cache.dart';
import 'export_service.dart';
import 'library_repository.dart';
import 'media_service.dart';
import 'page_block_store.dart';

/// Disposable OCR text and paper-local boxes, one per UTF-16 code unit.
class NoteOcrText {
  NoteOcrText(this.text, List<Rect> bounds)
    : characterBounds = List.unmodifiable(bounds) {
    if (text.length != bounds.length) {
      throw const FormatException('识别文字与坐标数量不一致');
    }
  }
  final String text;
  final List<Rect> characterBounds;

  factory NoteOcrText.fromResult(SystemOcrResult result, Size paper) {
    final text = StringBuffer();
    final bounds = <Rect>[];
    for (final line in result.lines) {
      if (text.isNotEmpty) {
        text.write('\n');
        bounds.add(Rect.zero);
      }
      text.write(line.text);
      final boxes = List<Rect>.filled(line.text.length, Rect.zero);
      var offset = 0;
      for (final word in line.words) {
        if (word.text.isEmpty) continue;
        final start = line.text.indexOf(word.text, offset);
        if (start < 0) continue;
        final mapped = Rect.fromLTRB(
          word.bounds.left / result.size.width * paper.width,
          word.bounds.top / result.size.height * paper.height,
          word.bounds.right / result.size.width * paper.width,
          word.bounds.bottom / result.size.height * paper.height,
        ).intersect(Offset.zero & paper);
        for (var i = start; i < start + word.text.length; i++) {
          boxes[i] = mapped.isEmpty ? Rect.zero : mapped;
        }
        offset = start + word.text.length;
      }
      bounds.addAll(boxes);
    }
    return NoteOcrText(text.toString(), bounds);
  }

  Map<String, dynamic> toJson() => {
    'text': text,
    'bounds': [
      for (final r in characterBounds) [r.left, r.top, r.width, r.height],
    ],
  };

  factory NoteOcrText.fromJson(Map<String, dynamic> json) {
    final bounds = <Rect>[];
    for (final value in json['bounds'] as List) {
      final numbers = value as List;
      if (numbers.length != 4 ||
          numbers.any((v) => v is! num || !v.isFinite) ||
          (numbers[2] as num) < 0 ||
          (numbers[3] as num) < 0) {
        throw const FormatException('识别文字坐标无效');
      }
      bounds.add(
        Rect.fromLTWH(
          (numbers[0] as num).toDouble(),
          (numbers[1] as num).toDouble(),
          (numbers[2] as num).toDouble(),
          (numbers[3] as num).toDouble(),
        ),
      );
    }
    return NoteOcrText(json['text'] as String, bounds);
  }
}

typedef NoteOcrRasterizer = Future<Uint8List> Function(
  NotePage page,
  double scale,
);

class _MemoEntry {
  _MemoEntry(this.page, this.version, this.text);
  final WeakReference<NotePage> page;
  final String version;
  final NoteOcrText text;
}

/// Sequential, cancellable page recognition using only the platform system API.
/// It reuses the existing renderer and disposable cache, never business storage.
class NoteOcrIndex {
  NoteOcrIndex(this.repository, this.media, {SystemOcr? system, this.rasterize})
    : system = system ?? SystemOcr();
  final LibraryRepository repository;
  final MediaService media;
  final SystemOcr system;
  final NoteOcrRasterizer? rasterize;
  Future<SystemOcrCapabilities>? _capabilities;
  static final _memo = Expando<Queue<_MemoEntry>>('note-system-ocr');
  Future<bool> available() async =>
      (await (_capabilities ??= system.capabilities())).available;

  static bool _recognizable(NoteObject object) =>
      object.type == ObjectType.ink || object.type == ObjectType.image;

  static bool _includeBackground(NotePage page, bool hasPdfText) =>
      page.background.kind == BackgroundKind.image ||
      (page.background.kind == BackgroundKind.pdf && !hasPdfText);

  static bool hasSource(NotePage page, {required bool hasPdfText}) =>
      _includeBackground(page, hasPdfText) || page.objects.any(_recognizable);

  Future<NoteOcrText?> read(
    NotePage page, {
    required bool hasPdfText,
    required bool Function() shouldContinue,
    String? committedKey,
    String? committedVersion,
  }) {
    if (!hasSource(page, hasPdfText: hasPdfText)) return Future.value();
    return readPage(
      () async => page,
      hasPdfText: hasPdfText,
      shouldContinue: shouldContinue,
      committedKey: committedKey,
      committedVersion: committedVersion,
    );
  }

  /// A verified committed result needs no ink decoding. The page root names
  /// the geometry; the entry records the versions of its source assets.
  Future<NoteOcrText?> readPage(
    Future<NotePage?> Function() load, {
    required bool hasPdfText,
    required bool Function() shouldContinue,
    String? committedKey,
    String? committedVersion,
  }) async {
    final epoch = repository.restoreEpoch;
    bool active() => shouldContinue() && repository.restoreEpoch == epoch;
    bool unchanged(Map<String, String?> assets) =>
        assets.entries.every((e) => repository.asset(e.key)?.sha256 == e.value);
    if (!active()) return null;
    final capabilities = await (_capabilities ??= system.capabilities());
    if (!active() || !capabilities.available) return null;
    final signature = jsonEncode([
      2,
      epoch,
      capabilities.languages,
      capabilities.maxImageDimension,
      hasPdfText,
    ]);
    final store = repository.store;
    final cache = store is PageBlockStore ? store.derivedCache : null;
    final version = committedVersion == null
        ? null
        : '$committedVersion:$signature';
    final key = committedKey == null ? null : 'ocr/$committedKey';
    if (cache != null && key != null && version != null) {
      try {
        final bytes = await cache.get(key, version);
        if (!active()) return null;
        if (bytes != null) {
          final row = decodeJsonMap(bytes);
          final assets = (row['assets'] as Map).cast<String, String?>();
          if (unchanged(assets)) return NoteOcrText.fromJson(row);
        }
      } catch (_) {
        // A damaged entry is rebuilt from the authoritative page.
      }
    }
    if (!active()) return null;
    final page = await load();
    if (page == null || !active()) return null;
    final assets = {
      for (final id in page.assetIds) id: repository.asset(id)?.sha256,
    };
    bool current() => active() && unchanged(assets);
    final memo = _memo[repository] ??= Queue<_MemoEntry>();
    final memoVersion = '$signature:${jsonEncode(assets)}';
    for (final entry in memo) {
      if (identical(entry.page.target, page) && entry.version == memoVersion) {
        return entry.text;
      }
    }

    final objects = page.objects.where(_recognizable).toList();
    final sourceBackground = _includeBackground(page, hasPdfText);
    if (objects.isEmpty && !sourceBackground) return null;
    final limit = math.min(2048, capabilities.maxImageDimension);
    final scale = math.min(2.0, limit / math.max(page.width, page.height));
    final rasterPage = page.copyWith(
      objects: objects,
      background: sourceBackground ? page.background : const PageBackground(),
    );
    final bytes = rasterize != null
        ? await rasterize!(rasterPage, scale)
        : await media.withExportCache(
            (cache) => ExportService(cache).renderImage(
              rasterPage,
              ExportOptions(
                format: ExportFormat.png,
                scale: scale,
                paperTheme: PaperTheme.light,
                adaptInkLightness: true,
                adjustPdfBackground: true,
              ),
            ),
          );
    if (!current()) return null;
    final recognized = await system.recognize(bytes);
    if (!current() || recognized == null) return null;
    final text = NoteOcrText.fromResult(recognized, page.size);
    _remember(memo, page, memoVersion, text);
    if (cache != null && key != null && version != null) {
      try {
        final encoded = encodeJson({'assets': assets, ...text.toJson()});
        if (encoded.length <= derivedCacheMaxEntryBytes && current()) {
          await cache.put(key, version, encoded);
        }
      } catch (_) {
        // Optional cache admission does not discard current recognition results.
      }
    }
    return current() ? text : null;
  }

  static void _remember(
    Queue<_MemoEntry> memo,
    NotePage page,
    String version,
    NoteOcrText text,
  ) {
    // Six immutable page results per repository, no source images retained.
    memo.removeWhere(
      (e) => e.page.target == null || identical(e.page.target, page),
    );
    memo.addLast(_MemoEntry(WeakReference(page), version, text));
    while (memo.length > 6) {
      memo.removeFirst();
    }
  }
}
