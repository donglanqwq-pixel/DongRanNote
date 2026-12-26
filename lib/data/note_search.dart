import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/painting.dart';

import '../core/geometry.dart';
import '../core/models.dart';
import '../core/note_text_layout.dart';
import 'derived_cache.dart';
import 'library_repository.dart';
import 'media_service.dart';
import 'note_ocr_index.dart';
import 'page_block_store.dart';
import 'pdf_search_text.dart';

enum NoteSearchSource { title, text, pdf, ocr }

/// A location in the text that was searched, not a mutable document reference.
class NoteSearchHit {
  NoteSearchHit({
    required this.noteId,
    required this.noteTitle,
    required this.pageId,
    required this.pageIndex,
    required this.source,
    required this.text,
    required this.start,
    required this.end,
    this.objectId,
    this.polygons = const [],
    this.anchorBounds,
  });

  final String noteId, noteTitle, pageId, text;
  final int pageIndex, start, end;
  final NoteSearchSource source;
  final String? objectId;
  final List<List<Offset>> polygons;

  /// Navigate to the text object when the matching glyphs are fully clipped.
  /// This rectangle is not a visible glyph and must not be painted as one.
  final Rect? anchorBounds;

  String get location => source == NoteSearchSource.title
      ? '笔记标题'
      : '第 ${pageIndex + 1} 页 · ${switch (source) {
          NoteSearchSource.pdf => 'PDF',
          NoteSearchSource.ocr => '识别文字',
          _ => '文字',
        }}';
  ({String text, int start, int end}) get excerpt {
    var from = (start - 28).clamp(0, text.length);
    var to = (end + 64).clamp(0, text.length);
    // Do not split UTF-16 surrogate pairs at the excerpt boundaries.
    if (from > 0 && _lowSurrogate(text.codeUnitAt(from))) from--;
    if (to < text.length && _lowSurrogate(text.codeUnitAt(to))) to++;
    final prefix = from > 0 ? '…' : '';
    return (
      text:
          '$prefix${text.substring(from, to).replaceAll(RegExp(r'[\r\n]'), ' ')}${to < text.length ? '…' : ''}',
      start: start - from + prefix.length,
      end: end - from + prefix.length,
    );
  }

  String get snippet => excerpt.text;

  Rect? get bounds {
    Rect? result;
    for (final polygon in polygons) {
      for (final point in polygon) {
        final rect = Rect.fromPoints(point, point);
        result = result == null ? rect : result.expandToInclude(rect);
      }
    }
    return result ?? anchorBounds;
  }

  bool sameLocation(NoteSearchHit other) =>
      noteId == other.noteId &&
      pageId == other.pageId &&
      source == other.source &&
      objectId == other.objectId &&
      start == other.start;

  static bool _lowSurrogate(int code) => code >= 0xdc00 && code <= 0xdfff;
}

class NoteSearchUpdate {
  const NoteSearchUpdate({this.hits = const [], this.issue});
  final List<NoteSearchHit> hits;

  /// A failed page does not hide results from other pages or notebooks.
  final String? issue;
}

class _SearchPage {
  _SearchPage(
    this.objects,
    this.pdf,
    this.assetId,
    this.assetVersion, {
    required this.hasOcrSource,
    this.isMarkdown = false,
    this.issue,
  });
  final List<NoteObject> objects;
  final PdfSearchText? pdf;
  final bool isMarkdown;
  final bool hasOcrSource;
  bool get hasPdfText => pdf?.text.trim().isNotEmpty ?? false;
  final String? assetId, assetVersion;
  final String? issue;

  Map<String, dynamic> toJson() => {
    'objects': objects.map((object) => object.toJson()).toList(),
    if (pdf != null) 'pdf': pdf!.toJson(),
    'assetId': assetId,
    'assetVersion': assetVersion,
    'hasOcrSource': hasOcrSource,
    if (isMarkdown) 'markdown': true,
  };

  factory _SearchPage.fromJson(Map<String, dynamic> json) => _SearchPage(
    (json['objects'] as List)
        .map(
          (value) =>
              NoteObject.fromJson(Map<String, dynamic>.from(value as Map)),
        )
        .toList(),
    json['pdf'] == null
        ? null
        : PdfSearchText.fromJson(Map<String, dynamic>.from(json['pdf'] as Map)),
    json['assetId'] as String?,
    json['assetVersion'] as String?,
    // An older index has no eligibility hint. Keep checking the original page.
    hasOcrSource: json['hasOcrSource'] as bool? ?? true,
    isMarkdown: json['markdown'] == true,
  );
}

/// Page-sized, cancellable search. Persistent entries are disposable derived
/// data; originals and export/backup formats are not changed by searching.
class NoteSearch {
  NoteSearch(this.repository, this.media, {NoteOcrIndex? ocr})
    : ocr = ocr ?? NoteOcrIndex(repository, media);
  final LibraryRepository repository;
  final MediaService media;
  final NoteOcrIndex ocr;

  static RegExp? pattern(String query) {
    final value = query.trim();
    return value.isEmpty
        ? null
        : RegExp(RegExp.escape(value), caseSensitive: false, unicode: true);
  }

  Stream<NoteSearchUpdate> library(
    String query, {
    required bool Function() shouldContinue,
    Iterable<NotebookCatalogEntry>? entries,
  }) async* {
    final expression = pattern(query);
    if (expression == null) return;
    final epoch = repository.restoreEpoch;
    final candidates =
        (entries ??
                repository.catalogEntries.where(
                  (entry) => entry.kind == NotebookKind.note,
                ))
            .toList();
    bool active() => shouldContinue() && repository.restoreEpoch == epoch;
    final blocks = repository.store is PageBlockStore
        ? repository.store as PageBlockStore
        : null;
    final cache = blocks?.derivedCache;
    final pendingOcr =
        <
          ({
            NotebookCatalogEntry entry,
            String pageId,
            int index,
            String? root,
            bool hasPdfText,
          })
        >[];
    for (final entry in candidates) {
      if (!active()) return;
      bool current() =>
          active() && identical(repository.catalogEntry(entry.id), entry);
      if (!current()) continue;
      final titleHits = _titleHits(
        entry.id,
        entry.title,
        entry.pageIds.first,
        expression,
      );
      if (titleHits.isNotEmpty) yield NoteSearchUpdate(hits: titleHits);
      for (var i = 0; i < entry.pageIds.length; i++) {
        if (!current()) break;
        final pageId = entry.pageIds[i];
        final key = 'page/${entry.id}/$pageId';
        final root = blocks?.pageRootFor(key);
        final version = root == null ? null : '1:$root';
        try {
          NotePage? page;
          _SearchPage? indexed;
          var needsCache = false;
          if (cache != null && version != null) {
            indexed = await _readCache(cache, 's/$key', version);
          }
          if (!current()) break;
          if (indexed == null) {
            page = await repository.readCatalogPage(
              entry,
              i,
              shouldContinue: current,
            );
            if (page == null || !current()) break;
            indexed = await _index(page);
            if (!current()) break;
            needsCache = indexed.issue == null;
          }
          if (!current()) break;
          final hits = _matches(
            indexed,
            entry.id,
            entry.title,
            pageId,
            i,
            expression,
          );
          if (hits.isNotEmpty) yield NoteSearchUpdate(hits: hits);
          if (!current()) break;
          if (indexed.issue != null) {
            yield NoteSearchUpdate(
              issue: '${entry.title} · 第 ${i + 1} 页：${indexed.issue}',
            );
          }
          // Publish useful matches before optional disk work. Await admission
          // here to keep at most one page's cache write in flight.
          if (!current()) break;
          if (needsCache &&
              cache != null &&
              version != null &&
              blocks?.pageRootFor(key) == root) {
            await _writeCache(cache, 's/$key', version, indexed);
          }
          if (!current()) break;
          if (indexed.hasOcrSource) {
            pendingOcr.add((
              entry: entry,
              pageId: pageId,
              index: i,
              root: root,
              hasPdfText: indexed.hasPdfText,
            ));
          }
        } catch (error) {
          if (!current()) break;
          yield NoteSearchUpdate(issue: '${entry.title} · 第 ${i + 1} 页：$error');
        }
        // Allow typing, cancellation and ordinary writes between page work.
        await Future<void>.delayed(Duration.zero);
      }
    }
    // Complete every ordinary page/title pass before starting slow system work.
    if (!active() || pendingOcr.isEmpty) return;
    try {
      if (!await ocr.available()) return;
    } catch (error) {
      if (active()) yield NoteSearchUpdate(issue: '系统识别：$error');
      return;
    }
    for (final job in pendingOcr) {
      if (!active()) return;
      bool current() =>
          active() &&
          identical(repository.catalogEntry(job.entry.id), job.entry);
      if (!current()) continue;
      final key = 'page/${job.entry.id}/${job.pageId}';
      if (blocks != null && blocks.pageRootFor(key) != job.root) continue;
      try {
        final page = await repository.readCatalogPage(
          job.entry,
          job.index,
          shouldContinue: current,
        );
        if (page == null || !current()) continue;
        final recognized = await ocr.read(
          page,
          hasPdfText: job.hasPdfText,
          shouldContinue: current,
          committedKey: key,
          committedVersion: job.root,
        );
        if (!current()) continue;
        if (recognized != null) {
          final found = _positionedMatches(
            recognized.text,
            recognized.characterBounds,
            NoteSearchSource.ocr,
            job.entry.id,
            job.entry.title,
            job.pageId,
            job.index,
            expression,
          );
          if (found.isNotEmpty) yield NoteSearchUpdate(hits: found);
        }
      } catch (error) {
        if (current()) {
          yield NoteSearchUpdate(
            issue: '${job.entry.title} · 第 ${job.index + 1} 页：$error',
          );
        }
      }
      await Future<void>.delayed(Duration.zero);
    }
  }

  /// Searches the editor's immutable snapshot, including edits not yet saved.
  /// Such entries never enter the persisted committed-page cache.
  Stream<NoteSearchUpdate> notebook(
    Notebook notebook,
    String query, {
    required bool Function() shouldContinue,
  }) async* {
    final expression = pattern(query);
    if (expression == null) return;
    final pendingOcr = <int, bool>{};
    for (var i = 0; i < notebook.pages.length; i++) {
      if (!shouldContinue()) return;
      final page = notebook.pages[i];
      try {
        final indexed = await _index(page);
        if (!shouldContinue()) return;
        final hits = _matches(
          indexed,
          notebook.id,
          notebook.title,
          page.id,
          i,
          expression,
        );
        if (hits.isNotEmpty) yield NoteSearchUpdate(hits: hits);
        if (indexed.issue != null) {
          yield NoteSearchUpdate(issue: '第 ${i + 1} 页：${indexed.issue}');
        }
        if (indexed.hasOcrSource) pendingOcr[i] = indexed.hasPdfText;
      } catch (error) {
        if (!shouldContinue()) return;
        yield NoteSearchUpdate(issue: '第 ${i + 1} 页：$error');
      }
      await Future<void>.delayed(Duration.zero);
    }
    for (final job in pendingOcr.entries) {
      if (!shouldContinue()) return;
      final page = notebook.pages[job.key];
      try {
        final recognized = await ocr.read(
          page,
          hasPdfText: job.value,
          shouldContinue: shouldContinue,
        );
        if (!shouldContinue()) return;
        if (recognized != null) {
          final found = _positionedMatches(
            recognized.text,
            recognized.characterBounds,
            NoteSearchSource.ocr,
            notebook.id,
            notebook.title,
            page.id,
            job.key,
            expression,
          );
          if (found.isNotEmpty) yield NoteSearchUpdate(hits: found);
        }
      } catch (error) {
        if (!shouldContinue()) return;
        yield NoteSearchUpdate(issue: '第 ${job.key + 1} 页：$error');
      }
      await Future<void>.delayed(Duration.zero);
    }
  }

  Future<_SearchPage> _index(NotePage page) async {
    PdfSearchText? pdf;
    String? issue;
    try {
      pdf = page.background.kind == BackgroundKind.markdown
          ? await media.markdown.search(
              page,
              () => media.bytes(page.background.assetId!),
            )
          : await media.readPdfSearchText(page);
    } catch (error) {
      issue = '$error';
    }
    return _SearchPage(
      page.objects.where((object) => object.type == ObjectType.text).toList(),
      pdf,
      page.background.kind.isDocument ? page.background.assetId : null,
      page.background.kind.isDocument
          ? repository.asset(page.background.assetId)?.sha256
          : null,
      hasOcrSource: NoteOcrIndex.hasSource(
        page,
        hasPdfText: pdf?.text.trim().isNotEmpty ?? false,
      ),
      issue: issue,
      isMarkdown: page.background.kind == BackgroundKind.markdown,
    );
  }

  Future<_SearchPage?> _readCache(
    DerivedCache cache,
    String key,
    String version,
  ) async {
    try {
      final bytes = await cache.get(key, version);
      if (bytes == null) return null;
      final page = _SearchPage.fromJson(
        jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>,
      );
      if (page.assetId != null &&
          repository.asset(page.assetId)?.sha256 != page.assetVersion) {
        return null;
      }
      return page;
    } catch (_) {
      // A derived entry can be rebuilt from the authoritative page.
      return null;
    }
  }

  Future<void> _writeCache(
    DerivedCache cache,
    String key,
    String version,
    _SearchPage page,
  ) async {
    try {
      final bytes = Uint8List.fromList(utf8.encode(jsonEncode(page.toJson())));
      if (bytes.length <= derivedCacheMaxEntryBytes) {
        await cache.put(key, version, bytes);
      }
    } catch (_) {
      // Cache admission is optional; the current search result remains usable.
    }
  }

  List<NoteSearchHit> _titleHits(
    String id,
    String title,
    String pageId,
    RegExp pattern,
  ) => [
    for (final match in pattern.allMatches(title))
      NoteSearchHit(
        noteId: id,
        noteTitle: title,
        pageId: pageId,
        pageIndex: 0,
        source: NoteSearchSource.title,
        text: title,
        start: match.start,
        end: match.end,
      ),
  ];

  List<NoteSearchHit> _matches(
    _SearchPage page,
    String id,
    String title,
    String pageId,
    int pageIndex,
    RegExp pattern,
  ) {
    final hits = <NoteSearchHit>[];
    for (final object in page.objects) {
      final matches = pattern.allMatches(object.text).toList();
      if (matches.isEmpty) continue;
      final painter = layoutNoteText(object);
      try {
        for (final match in matches) {
          final polygons = <List<Offset>>[];
          for (final box in painter.getBoxesForSelection(
            TextSelection(baseOffset: match.start, extentOffset: match.end),
          )) {
            final clipped = box.toRect().intersect(
              Rect.fromLTWH(0, 0, object.width, object.height),
            );
            if (!clipped.isEmpty) {
              polygons.add(
                _corners(clipped).map((p) => objectToPage(object, p)).toList(),
              );
            }
          }
          hits.add(
            NoteSearchHit(
              noteId: id,
              noteTitle: title,
              pageId: pageId,
              pageIndex: pageIndex,
              source: NoteSearchSource.text,
              objectId: object.id,
              text: object.text,
              start: match.start,
              end: match.end,
              polygons: polygons,
              anchorBounds: objectBounds(object),
            ),
          );
        }
      } finally {
        painter.dispose();
      }
    }
    final pdf = page.pdf;
    if (pdf != null) {
      hits.addAll(
        _positionedMatches(
          pdf.text,
          pdf.characterBounds,
          page.isMarkdown ? NoteSearchSource.text : NoteSearchSource.pdf,
          id,
          title,
          pageId,
          pageIndex,
          pattern,
        ),
      );
    }
    return hits;
  }

  List<NoteSearchHit> _positionedMatches(
    String text,
    List<Rect> characterBounds,
    NoteSearchSource source,
    String id,
    String title,
    String pageId,
    int pageIndex,
    RegExp pattern,
  ) {
    final hits = <NoteSearchHit>[];
    for (final match in pattern.allMatches(text)) {
      final rectangles = characterBounds
          .sublist(match.start, match.end)
          .where((r) => !r.isEmpty);
      final lines = <Rect>[];
      for (final rect in rectangles) {
        if (lines.isNotEmpty) {
          final last = lines.last;
          final overlap = last.intersect(rect);
          final sameLine =
              overlap.height >
              (last.height < rect.height ? last.height : rect.height) * .5;
          final close =
              rect.left <= last.right + last.height &&
              rect.right >= last.left - last.height;
          if (sameLine && close) {
            lines[lines.length - 1] = last.expandToInclude(rect);
            continue;
          }
        }
        lines.add(rect);
      }
      final polygons = lines.map(_corners).toList();
      if (polygons.isEmpty) continue;
      hits.add(
        NoteSearchHit(
          noteId: id,
          noteTitle: title,
          pageId: pageId,
          pageIndex: pageIndex,
          source: source,
          text: text,
          start: match.start,
          end: match.end,
          polygons: polygons,
        ),
      );
    }
    return hits;
  }

  static List<Offset> _corners(Rect r) => [
    r.topLeft,
    r.topRight,
    r.bottomRight,
    r.bottomLeft,
  ];
}
