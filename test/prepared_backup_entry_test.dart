import 'dart:typed_data';
import 'dart:ui';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_models.dart';
import 'package:lightweight_notes/data/safe_archive.dart';

Notebook note(
  String id, {
  String? folderId,
  String? assetId,
  String pageId = 'page',
  List<InkPoint> points = const [],
}) => Notebook(
  id: id,
  title: 'prepared 合成',
  folderId: folderId,
  pages: [
    NotePage(
      id: pageId,
      objects: [
        NoteObject(id: '${id}_ink', type: ObjectType.ink, points: points),
        if (assetId != null)
          NoteObject(
            id: '${id}_image',
            type: ObjectType.image,
            assetId: assetId,
          ),
      ],
    ),
  ],
);
Future<PreparedNotebookExportEntry> prepared(Notebook n) async =>
    parsePreparedNotebookExportEntry(
      (await prepareNotebookExportEntry(n, shouldContinue: () => true))!,
    );
Future<Uint8List> assemble(
  List<PreparedNotebookExportEntry> notes, {
  List<NoteFolder> folders = const [],
  Map<String, dynamic> settings = const {},
  Map<String, AssetRecord> assets = const {},
  Map<String, Uint8List> assetBytes = const {},
  ArchiveLimits limits = const ArchiveLimits(),
}) => assemblePreparedBackup(
  notebooks: notes,
  folders: folders,
  settings: settings,
  assets: assets,
  assetBytes: assetBytes,
  recent: {'first': 'yesterday'},
  limits: limits,
);

void main() {
  test('mixed export keeps catalog order and shares validation across sources', () async {
    final first = note('a', pageId: 'p1');
    final second = note('b', pageId: 'p2');
    final third = note('c', pageId: 'p3');
    final cached = await prepared(second);
    Future<Uint8List> export(List<Notebook> live, List<String> order) =>
        assemblePreparedBackup(
          notebooks: [cached],
          live: live,
          order: order,
          assets: const {},
          assetBytes: const {},
          folders: const [],
          settings: const {},
          recent: const {},
        );
    final bytes = await export([third, first], ['a', 'b', 'c']);
    final result = const SafeArchiveCodec().decode(bytes, expectBackup: true);
    expect(result.snapshot.notebooks.map((n) => n.id), ['a', 'b', 'c']);
    await expectLater(export([first], ['a', 'a']), throwsFormatException);
    final collision = note('a', pageId: 'p2');
    await expectLater(export([collision], ['a', 'b']), throwsFormatException);
  });

  test('ink budget follows pages across live and cached backup paths', () async {
    const samples = [InkPoint(1, 2), InkPoint(3, 4, pressure: .7)];
    final first = note('first', pageId: 'first-page', points: samples);
    final second = note('second', pageId: 'second-page', points: samples);
    final book = first.copyWith(pages: [...first.pages, ...second.pages]);
    final other = note('other', pageId: 'other-page', points: samples);
    LibrarySnapshot library(Notebook n) => LibrarySnapshot(
      notebooks: [n, other],
      folders: [],
      assets: {},
      assetBytes: {},
      settings: {},
    );
    const limits = ArchiveLimits(maxInkPoints: 2);
    const codec = SafeArchiveCodec(limits: limits);
    final snapshot = library(book);
    final cached = await prepared(book);
    final live = await prepareLiveNotebookExportEntry(other);
    expect(cached.pointCount, 4);
    for (final bytes in [
      codec.encode(snapshot, backup: true),
      await assemble([cached, live], limits: limits),
    ]) {
      final restored = codec.decode(bytes, expectBackup: true).snapshot;
      expect(restored.notebooks.map((n) => n.toJson()),
          snapshot.notebooks.map((n) => n.toJson()));
    }

    // Same samples, but now both strokes are on one page.
    final crowded = first.copyWith(pages: [
      first.pages.single.copyWith(objects: [
        ...first.pages.single.objects,
        ...second.pages.single.objects,
      ]),
    ]);
    final tooDense = library(crowded);
    expect(() => codec.encode(tooDense, backup: true), throwsFormatException);
    final bytes = const SafeArchiveCodec().encode(tooDense, backup: true);
    expect(() => codec.decode(bytes), throwsFormatException);
    await expectLater(
      assemble([await prepared(crowded), live], limits: limits),
      throwsFormatException,
    );
  });

  test('cached and live backup preserve detached cross-page view IDs', () async {
    Notebook sample(String id) => Notebook(id: 'book', title: 'test', pages: [
      NotePage(id: 'page', objects: [NoteObject(id: id, type: ObjectType.ink)]),
    ]);
    const viewId = 'ink@oldpage@page';
    final book = sample(viewId);
    for (final entry in [await prepared(book), await prepareLiveNotebookExportEntry(book)]) {
      final bytes = await assemble([entry]);
      final decoded = const SafeArchiveCodec().decode(bytes, expectBackup: true);
      expect(decoded.snapshot.notebooks.single.pages.single.objects.single.id, viewId);
    }
    for (final bad in ['ink@../page', 'ink@@page', 'ink@', '@page']) {
      await expectLater(prepared(sample(bad)), throwsFormatException);
    }
    await expectLater(prepared(note('book@page')), throwsFormatException);
    await expectLater(prepared(note('book', pageId: 'page@bad')), throwsFormatException);
    await expectLater(prepared(note('book', assetId: 'asset@bad')), throwsFormatException);
  });

  test('mixed backup accepts live and cached entries with the same checks', () async {
    final cachedNote = note('cached', pageId: 'cached-page');
    final liveNote = note(
      'live',
      pageId: 'live-page',
      points: List.generate(
        300,
        (i) => InkPoint(
          i * .25,
          i.isOdd ? -0.0 : .125,
          time: i * 2.0,
          pressure: .75,
          tilt: .1,
          orientation: -.33,
        ),
      ),
    );
    final cold = await prepareLiveNotebookExportEntry(liveNote);
    final cached = await prepared(liveNote);
    expect(cold.digest, cached.digest);
    expect(cold.pointCount, cached.pointCount);
    expect(cold.ids, cached.ids);
    final archive = await assemble([await prepared(cachedNote), cold]);
    final decoded = const SafeArchiveCodec().decode(archive, expectBackup: true);
    expect(decoded.snapshot.notebooks.map((n) => n.toJson()), [
      cachedNote.toJson(),
      liveNote.toJson(),
    ]);
    expect(decoded.snapshot.notebooks.last.pages.single.objects.single.points[1].y.isNegative, isTrue);
    await expectLater(
      prepareLiveNotebookExportEntry(note('bad/id')),
      throwsFormatException,
    );
    await expectLater(assemble([cold, cached]), throwsFormatException);
  });

  test(
    'prepared backup roundtrips full content, media, metadata and v1',
    () async {
      final n = note(
        'first',
        folderId: 'folder',
        assetId: 'asset',
        points: List.generate(
          300,
          (i) => InkPoint(i + 1.25, -2.5, pressure: .7),
        ),
      );
      final entry = await prepared(n);
      expect(entry.id, 'first');
      expect(entry.assetIds, {'asset'});
      expect(entry.pointCount, 300);
      final data = Uint8List.fromList([1, 2, 3, 4]);
      final archive = await assemble(
        [entry],
        folders: [const NoteFolder(id: 'folder', name: '目录')],
        assets: {
          'asset': AssetRecord(
            id: 'asset',
            filename: 'media',
            mimeType: 'image/png',
            size: 4,
            sha256: sha256.convert(data).toString(),
          ),
        },
        assetBytes: {'asset': data},
        settings: {'theme': 'dark'},
      );
      final decoded = const SafeArchiveCodec().decode(
        archive,
        expectBackup: true,
      );
      expect(decoded.snapshot.notebooks.single.toJson(), n.toJson());
      expect(decoded.snapshot.assetBytes['asset'], data);
      expect(decoded.snapshot.settings, {'theme': 'dark'});
      expect(decoded.snapshot.recent, {'first': 'yesterday'});
      expect(decoded.snapshot.folders.single.id, 'folder');
    },
  );
  test(
    'cache corruption differs from invalid source model and owns buffers',
    () async {
      final n = note('first');
      final bytes = (await prepareNotebookExportEntry(
        n,
        shouldContinue: () => true,
      ))!;
      final entry = await parsePreparedNotebookExportEntry(bytes);
      bytes[bytes.length - 40] ^= 1;
      await expectLater(
        parsePreparedNotebookExportEntry(bytes),
        throwsA(isA<InvalidPreparedNotebookExportEntry>()),
      );
      final decoded = const SafeArchiveCodec().decode(await assemble([entry]));
      expect(decoded.snapshot.notebooks.single.toJson(), n.toJson());
      await expectLater(
        prepareNotebookExportEntry(note('bad/id'), shouldContinue: () => true),
        throwsA(
          isA<FormatException>().having(
            (e) => e is InvalidPreparedNotebookExportEntry,
            'cache error',
            false,
          ),
        ),
      );
      await expectLater(
        prepareNotebookExportEntry(
          note('invalid', points: [const InkPoint(double.nan, 0)]),
          shouldContinue: () => true,
        ),
        throwsFormatException,
      );
      await expectLater(
        prepareNotebookExportEntry(
          Notebook(id: 'empty', title: ''),
          shouldContinue: () => true,
        ),
        throwsFormatException,
      );
      await expectLater(
        prepareNotebookExportEntry(
          note('invalid').copyWith(
            pages: [
              NotePage(
                id: 'p',
                objects: [NoteObject(id: 'o', type: ObjectType.image)],
              ),
            ],
          ),
          shouldContinue: () => true,
        ),
        throwsFormatException,
      );
      await expectLater(
        prepareNotebookExportEntry(
          note('invalid').copyWith(
            pages: [
              NotePage(
                id: 'p',
                objects: [
                  NoteObject(
                    id: 'o',
                    type: ObjectType.image,
                    assetId: 'a',
                    crop: const Rect.fromLTWH(2, 0, 1, 1),
                  ),
                ],
              ),
            ],
          ),
          shouldContinue: () => true,
        ),
        throwsFormatException,
      );
    },
  );
  test(
    'cross-note ids, folder tree, current media and aggregate limits checked',
    () async {
      final a = await prepared(note('first'));
      final b = await prepared(note('second'));
      await expectLater(assemble([a, b]), throwsFormatException);
      final folderNote = await prepared(
        note('third', folderId: 'folder', pageId: 'p3'),
      );
      await expectLater(assemble([folderNote]), throwsFormatException);
      await expectLater(
        assemble(
          [a],
          folders: [const NoteFolder(id: 'f', name: '', parentId: 'f')],
        ),
        throwsFormatException,
      );
      await expectLater(
        assemble(
          [a],
          folders: [const NoteFolder(id: 'first', name: '')],
        ),
        throwsFormatException,
      );
      final image = await prepared(note('image', assetId: 'asset'));
      await expectLater(assemble([image]), throwsFormatException);
      final data = Uint8List.fromList([1]);
      await expectLater(
        assemble(
          [image],
          assets: {
            'asset': const AssetRecord(
              id: 'asset',
              filename: '',
              mimeType: '',
              size: 1,
              sha256: 'wrong',
            ),
          },
          assetBytes: {'asset': data},
        ),
        throwsFormatException,
      );
      final p = await prepared(
        note('points', points: [const InkPoint(0, 0), const InkPoint(1, 1)]),
      );
      await expectLater(
        assemble([p], limits: const ArchiveLimits(maxInkPoints: 1)),
        throwsFormatException,
      );
      await expectLater(
        assemble([a], limits: const ArchiveLimits(maxExpandedBytes: 10)),
        throwsFormatException,
      );
      await expectLater(
        assemble([a], settings: {'theme': 'bad'}),
        throwsFormatException,
      );
    },
  );
  test('cancelled preparation never publishes a stale entry', () async {
    expect(
      await prepareNotebookExportEntry(
        note('cancel'),
        shouldContinue: () => false,
      ),
      isNull,
    );
    var allowed = true;
    final pending = prepareNotebookExportEntry(
      note(
        'cancel',
        points: List.generate(10000, (i) => InkPoint(i.toDouble(), 0)),
      ),
      shouldContinue: () => allowed,
    );
    allowed = false;
    expect(await pending, isNull);
  });
  test('web long single stroke yields within preparation', () async {
    if (!kIsWeb) return;
    var allowed = true;
    final pending = prepareNotebookExportEntry(
      note(
        'long',
        points: List.generate(100000, (i) => InkPoint(i.toDouble(), 0)),
      ),
      shouldContinue: () => allowed,
    );
    await Future<void>.delayed(Duration.zero);
    allowed = false;
    expect(await pending, isNull);
  });
}
