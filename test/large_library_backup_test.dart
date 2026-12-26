import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';

// Opt-in slow repository round trip; never reads a personal library.
// ./tool/run_project.ps1 flutter test --no-pub --concurrency=1 --dart-define=NOTE_LARGE_LIBRARY_BACKUP=true test/large_library_backup_test.dart
const _enabled = bool.fromEnvironment('NOTE_LARGE_LIBRARY_BACKUP');
const _books = 8;
const _pages = 8;
const _strokes = 128;
const _samples = 257;
const _totalSamples = _books * _pages * _strokes * _samples; // 2,105,344
const _trashBook = _books - 1;

String _title(int book) => 'Generated backup book $book';

// Binary fractions survive both JSON and the page codec exactly. Every stroke
// has its own seed; varying all six columns avoids an artificial compression
// ratio caused by millions of identical points. No large random list is kept.
InkPoint _sample(int book, int page, int stroke, int index) {
  final ordinal =
      (((book * _pages + page) * _strokes + stroke) * _samples) + index;
  var state = (ordinal * 1664525 + 1013904223) & 0xffffffff;
  final jitterX = (state >> 12) & 1023;
  state = (state * 1664525 + 1013904223) & 0xffffffff;
  final jitterY = (state >> 12) & 1023;
  state = (state * 1664525 + 1013904223) & 0xffffffff;
  final pressure = (state >> 12) & 1023;
  state = (state * 1664525 + 1013904223) & 0xffffffff;
  final tilt = (state >> 12) & 1023;
  state = (state * 1664525 + 1013904223) & 0xffffffff;
  final orientation = (state >> 12) & 1023;
  return InkPoint(
    index / 2 + jitterX / 1024,
    stroke * 4 + (index % 31) / 8 + jitterY / 1024,
    time: stroke * 1024 + index * 2 + jitterY / 1024,
    pressure: pressure / 1024,
    tilt: tilt / 1024,
    orientation: (orientation - 512) / 256,
  );
}

Notebook _notebook(int book) => Notebook(
  id: 'generated-book-$book',
  title: _title(book),
  createdAt: DateTime.utc(2026, 1, 1),
  updatedAt: DateTime.utc(2026, 1, 1),
  pages: [
    for (var page = 0; page < _pages; page++)
      NotePage(
        id: 'generated-page-$book-$page',
        objects: [
          for (var stroke = 0; stroke < _strokes; stroke++)
            NoteObject(
              id: 'generated-ink-$book-$page-$stroke',
              type: ObjectType.ink,
              points: [
                for (var index = 0; index < _samples; index++)
                  _sample(book, page, stroke, index),
              ],
            ),
        ],
      ),
  ],
);

Future<LibraryRepository> _open(MemoryKeyValueStore backing) async =>
    LibraryRepository.openCatalog(store: await PageBlockStore.open(backing));

Future<Uint8List> _exportGeneratedLibrary() async {
  final repository = await _open(MemoryKeyValueStore());
  try {
    for (var book = 0; book < _books; book++) {
      final notebook = _notebook(book);
      // Each book is independently small enough for the unchanged 96 MiB
      // entry bound; it is the aggregate point count that exceeds 2 million.
      expect(encodeJson(notebook.toJson()).length, lessThan(32 * 1024 * 1024));
      await repository.saveNotebook(notebook);
    }
    await repository.trashNotebooks(['generated-book-$_trashBook']);
    expect(repository.catalogEntries, hasLength(_books));
    return await repository.exportBackup();
  } finally {
    await repository.close();
  }
}

Future<void> _restoreLibrary(
  MemoryKeyValueStore backing,
  Uint8List backup,
) async {
  final repository = await _open(backing);
  try {
    expect(repository.catalogEntries, isEmpty);
    final prepared = await repository.prepareBackup(backup);
    final summary = await repository.restorePreparedBackups([prepared]);
    expect(summary.noteCount, _books);
    expect(summary.pageCount, _books * _pages);
    expect(repository.catalogEntries, hasLength(_books));
  } finally {
    await repository.close();
  }
}

void _verifyNotebook(Notebook notebook, int book, {required bool inTrash}) {
  expect(notebook.title, _title(book));
  expect(notebook.deletedAt != null, inTrash);
  expect(notebook.pages, hasLength(_pages));
  expect(notebook.pages.map((page) => page.id).toSet(), hasLength(_pages));
  final objectIds = <String>{};
  for (var page = 0; page < _pages; page++) {
    final objects = notebook.pages[page].objects;
    expect(objects, hasLength(_strokes));
    for (var stroke = 0; stroke < _strokes; stroke++) {
      final object = objects[stroke];
      expect(objectIds.add(object.id), isTrue);
      expect(object.type, ObjectType.ink);
      expect(object.points, hasLength(_samples));
      // Compare every point, not a digest or only an aggregate count. This
      // catches duplicated, reordered and missing samples inside each stroke,
      // including pressure, time, tilt and orientation at its ends/middle.
      for (var index = 0; index < _samples; index++) {
        final expected = _sample(book, page, stroke, index);
        final actual = object.points[index];
        if (!actual.sameSampleAs(expected)) {
          fail(
            'book=$book page=$page stroke=$stroke sample=$index: '
            '${actual.toJson()} != ${expected.toJson()}',
          );
        }
      }
    }
  }
}

const _continuedInk = InkPoint(
  101.125,
  202.25,
  time: 3.5,
  pressure: .875,
  tilt: .25,
  orientation: -.5,
);

void main() {
  test(
    'whole-library backup restores over two million samples and recycled ink',
    () async {
      expect(_totalSamples, greaterThan(2000000));
      final elapsed = Stopwatch()..start();
      final backup = await _exportGeneratedLibrary();
      final backing = MemoryKeyValueStore();
      await _restoreLibrary(backing, backup);

      // A fresh repository and fresh page-store wrapper must reload committed
      // bytes, rather than the restore operation's in-memory notebook cache.
      final reopened = await _open(backing);
      late String continuedBookId;
      late String recycledBookId;
      try {
        final catalog = reopened.catalogEntries;
        expect(catalog, hasLength(_books));
        expect(catalog.map((entry) => entry.id).toSet(), hasLength(_books));
        expect(catalog.where((entry) => entry.deletedAt == null), hasLength(7));
        expect(catalog.where((entry) => entry.deletedAt != null), hasLength(1));
        var checkedSamples = 0;
        for (var book = 0; book < _books; book++) {
          // Merge restores can remap IDs; the unique generated title is the
          // user-visible identity. Do not rely on the source's internal IDs.
          final entry = catalog.singleWhere(
            (item) => item.title == _title(book),
          );
          final notebook = await reopened.loadNotebook(entry.id);
          _verifyNotebook(notebook, book, inTrash: book == _trashBook);
          checkedSamples += notebook.pages.fold(
            0,
            (sum, page) =>
                sum +
                page.objects.fold(
                  0,
                  (sum, object) => sum + object.points.length,
                ),
          );
          if (book == 0) continuedBookId = entry.id;
          if (book == _trashBook) recycledBookId = entry.id;
        }
        expect(checkedSamples, _totalSamples);

        // Continue writing after restore, and recover the recycled notebook
        // through the same repository operations used by the application.
        final note = await reopened.loadNotebook(continuedBookId);
        await reopened.saveNotebook(
          note.copyWith(
            pages: [
              note.pages.first.copyWith(
                objects: [
                  ...note.pages.first.objects,
                  NoteObject(
                    id: 'continued-after-backup',
                    type: ObjectType.ink,
                    points: const [_continuedInk],
                  ),
                ],
              ),
              ...note.pages.skip(1),
            ],
          ),
        );
        await reopened.restoreNotebooks([recycledBookId]);
      } finally {
        await reopened.close();
      }

      final written = await _open(backing);
      try {
        expect(written.catalogEntries, hasLength(_books));
        expect(
          written.catalogEntries.every((entry) => entry.deletedAt == null),
          isTrue,
        );
        final continued = await written.loadNotebook(continuedBookId);
        expect(continued.pages.first.objects, hasLength(_strokes + 1));
        final last = continued.pages.first.objects.last;
        expect(last.id, 'continued-after-backup');
        expect(last.points, hasLength(1));
        expect(last.points.single.sameSampleAs(_continuedInk), isTrue);
        _verifyNotebook(
          continued.copyWith(
            pages: [
              continued.pages.first.copyWith(
                objects: continued.pages.first.objects.take(_strokes).toList(),
              ),
              ...continued.pages.skip(1),
            ],
          ),
          0,
          inTrash: false,
        );
        final recovered = await written.loadNotebook(recycledBookId);
        expect(recovered.deletedAt, isNull);
        _verifyNotebook(recovered, _trashBook, inTrash: false);
      } finally {
        await written.close();
      }
      print(
        'large-library backup: books=$_books pages=${_books * _pages} '
        'samples=$_totalSamples archiveBytes=${backup.length} '
        'elapsedMs=${elapsed.elapsedMilliseconds}; '
        'isolated repository round trip, not device UI acceptance',
      );
    },
    skip: !_enabled,
    timeout: const Timeout(Duration(minutes: 10)),
  );
}
