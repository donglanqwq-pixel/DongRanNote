import 'dart:convert';

import 'package:flutter/painting.dart';

import '../core/geometry.dart';
import '../core/models.dart';
import '../core/paper_space.dart';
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

/// The persisted index is addressed only by a committed catalog entry. Editor
/// locations point directly at their immutable, possibly unsaved paper.
class _SearchTarget {
  _SearchTarget.committed(NotebookCatalogEntry book, this.index)
    : entry = book,
      page = null,
      id = book.id,
      title = book.title,
      pageId = book.pageIds[index];
  _SearchTarget.editor(Notebook book, this.index)
    : entry = null,
      page = book.pages[index],
      id = book.id,
      title = book.title,
      pageId = book.pages[index].id;

  final NotebookCatalogEntry? entry;
  final NotePage? page;
  final String id, title, pageId;
  final int index;
  String? get key => entry == null ? null : 'page/$id/$pageId';

  Future<NotePage?> load(LibraryRepository repo, bool Function() current) =>
      entry == null
      ? Future.value(page)
      : repo.readCatalogPage(entry!, index, shouldContinue: current);

  NoteSearchUpdate failure(Object error) {
    final prefix = entry == null ? '' : '$title · ';
    return NoteSearchUpdate(issue: '$prefix第 ${index + 1} 页：$error');
  }

  NoteSearchHit hit(
    NoteSearchSource source,
    String text,
    Match match, {
    String? objectId,
    List<List<Offset>> polygons = const [],
    Rect? anchorBounds,
  }) => NoteSearchHit(
    noteId: id,
    noteTitle: title,
    pageId: pageId,
    pageIndex: index,
    source: source,
    text: text,
    start: match.start,
    end: match.end,
    objectId: objectId,
    polygons: polygons,
    anchorBounds: anchorBounds,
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
    bool active() => shouldContinue() && repository.restoreEpoch == epoch;
    final books =
        entries?.toList() ??
        repository.catalogEntries.where(
          (entry) => entry.kind == NotebookKind.note,
        );
    Iterable<_SearchTarget> targets() sync* {
      for (final entry in books) {
        for (var i = 0; i < entry.pageIds.length; i++) {
          if (!active()) return;
          if (!identical(repository.catalogEntry(entry.id), entry)) break;
          yield _SearchTarget.committed(entry, i);
        }
      }
    }

    yield* _search(targets(), expression, active);
  }

  Stream<NoteSearchUpdate> notebook(
    Notebook notebook,
    String query, {
    required bool Function() shouldContinue,
  }) async* {
    final expression = pattern(query);
    if (expression == null) return;
    yield* _search(
      Iterable.generate(
        notebook.pages.length,
        (i) => _SearchTarget.editor(notebook, i),
      ),
      expression,
      shouldContinue,
    );
  }

  /// Ordinary hits from every page precede system OCR. The deferred queue holds
  /// no decoded library pages, PDFs or rendered images.
  Stream<NoteSearchUpdate> _search(
    Iterable<_SearchTarget> targets,
    RegExp expression,
    bool Function() active,
  ) async* {
    final store = repository.store;
    final blocks = store is PageBlockStore ? store : null;
    final cache = blocks?.derivedCache;
    final pending = <({_SearchTarget target, String? root, bool hasPdfText})>[];
    bool valid(_SearchTarget t) =>
        active() &&
        (t.entry == null || identical(repository.catalogEntry(t.id), t.entry));

    for (final target in targets) {
      if (!active()) return;
      bool current() => valid(target);
      if (target.entry != null && target.index == 0) {
        final hits = [
          for (final match in expression.allMatches(target.title))
            target.hit(NoteSearchSource.title, target.title, match),
        ];
        if (hits.isNotEmpty) yield NoteSearchUpdate(hits: hits);
        if (!current()) continue;
      }
      final key = target.key;
      final root = key == null ? null : blocks?.pageRootFor(key);
      final version = root == null ? null : '1:$root';
      try {
        final cached = cache != null && version != null
            ? await _readCache(cache, 's/$key', version)
            : null;
        if (!current()) continue;
        var indexed = cached;
        if (indexed == null) {
          final page = await target.load(repository, current);
          if (page == null || !current()) continue;
          indexed = await _index(page);
          if (!current()) continue;
        }
        final hits = _matches(indexed, target, expression);
        if (hits.isNotEmpty) yield NoteSearchUpdate(hits: hits);
        if (!current()) continue;
        if (indexed.issue case final issue?) {
          yield target.failure(issue);
        } else if (cached == null &&
            cache != null &&
            version != null &&
            key != null &&
            blocks?.pageRootFor(key) == root) {
          // Publish first, then bound optional cache writes to one at a time.
          await _writeCache(cache, 's/$key', version, indexed);
        }
        if (indexed.hasOcrSource && current()) {
          pending.add((
            target: target,
            root: root,
            hasPdfText: indexed.hasPdfText,
          ));
        }
      } catch (error) {
        if (current()) yield target.failure(error);
      }
      await Future<void>.delayed(Duration.zero);
    }

    if (pending.isEmpty || !active()) return;
    try {
      if (!await ocr.available()) return;
    } catch (error) {
      if (active()) yield NoteSearchUpdate(issue: '系统识别：$error');
      return;
    }
    for (final job in pending) {
      if (!active()) return;
      final target = job.target, key = target.key;
      bool current() =>
          valid(target) &&
          (key == null || blocks?.pageRootFor(key) == job.root);
      if (!current()) continue;
      try {
        final recognized = await ocr.readPage(
          () => target.load(repository, current),
          hasPdfText: job.hasPdfText,
          shouldContinue: current,
          committedKey: key,
          committedVersion: job.root,
        );
        if (current() && recognized != null) {
          final hits = _positionedMatches(
            recognized.text,
            recognized.characterBounds,
            NoteSearchSource.ocr,
            target,
            expression,
          );
          if (hits.isNotEmpty) yield NoteSearchUpdate(hits: hits);
        }
      } catch (error) {
        if (current()) yield target.failure(error);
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
    if (pdf != null && page.folds.isNotEmpty) {
      pdf = PdfSearchText(
        text: pdf.text,
        characterBounds: [
          for (final box in pdf.characterBounds)
            box.isEmpty ? box : box.translate(0, page.displayY(box.center.dy) - box.center.dy),
        ],
      );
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
      final bytes = encodeJson(page.toJson());
      if (bytes.length <= derivedCacheMaxEntryBytes) {
        await cache.put(key, version, bytes);
      }
    } catch (_) {
      // Cache admission is optional; the current search result remains usable.
    }
  }

  List<NoteSearchHit> _matches(
    _SearchPage page,
    _SearchTarget target,
    RegExp pattern,
  ) {
    final hits = <NoteSearchHit>[];
    for (final object in page.objects) {
      final matches = pattern.allMatches(object.text).toList();
      if (matches.isEmpty) continue;
      final bounds = objectBounds(object);
      final clip = Rect.fromLTWH(0, 0, object.width, object.height);
      final painter = layoutNoteText(object);
      try {
        for (final match in matches) {
          final polygons = <List<Offset>>[];
          for (final box in painter.getBoxesForSelection(
            TextSelection(baseOffset: match.start, extentOffset: match.end),
          )) {
            final clipped = box.toRect().intersect(clip);
            if (!clipped.isEmpty) {
              polygons.add(
                _corners(clipped).map((p) => objectToPage(object, p)).toList(),
              );
            }
          }
          hits.add(
            target.hit(
              NoteSearchSource.text,
              object.text,
              match,
              objectId: object.id,
              polygons: polygons,
              anchorBounds: bounds,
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
          target,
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
    _SearchTarget target,
    RegExp pattern,
  ) {
    final hits = <NoteSearchHit>[];
    for (final match in pattern.allMatches(text)) {
      final lines = <Rect>[];
      for (var i = match.start; i < match.end; i++) {
        final rect = characterBounds[i];
        if (rect.isEmpty) continue;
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
      hits.add(target.hit(source, text, match, polygons: polygons));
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
