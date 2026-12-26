import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/ui/note_painter.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';

class _ObservedStore extends MemoryKeyValueStore
    implements BatchKeyValueReader {
  int reads = 0, batches = 0, readBytes = 0;
  void reset() {
    reads = 0;
    batches = 0;
    readBytes = 0;
  }

  @override
  Future<Uint8List?> read(String key) async {
    reads++;
    final bytes = await super.read(key);
    readBytes += bytes?.length ?? 0;
    return bytes;
  }

  @override
  Future<Map<String, Uint8List?>> readMany(Iterable<String> keys) async {
    batches++;
    return {for (final key in keys) key: await read(key)};
  }
}

void main() {
  test('measure snapshot preview and independent copy', () async {
    final path = Platform.environment['NOTE_SNAPSHOT_FIXTURE'];
    final note = path == null
        ? Notebook(
            id: 'n',
            title: 'Fixture',
            pages: [
              for (var p = 0; p < 3; p++)
                NotePage(
                  id: 'p$p',
                  objects: [
                    for (var o = 0; o < 400; o++)
                      NoteObject(
                        id: 'i$p-$o',
                        type: ObjectType.ink,
                        points: [
                          for (var i = 0; i < 128; i++)
                            InkPoint(
                              o % 30 * 18 + i / 4,
                              o ~/ 30 * 40 + math.sin(i / 8) * 10,
                              pressure: .5 + .4 * math.sin(i / 9),
                            ),
                        ],
                      ),
                  ],
                ),
              NotePage(id: 'tail', automaticBlank: true),
            ],
          )
        : const SafeArchiveCodec()
              .decode(await File(path).readAsBytes())
              .snapshot
              .notebooks
              .single;
    final raw = _ObservedStore();
    final store = await PageBlockStore.open(
      raw,
      snapshots: AutomaticSnapshotPolicy(
        interval: Duration(minutes: 15),
        maxPerNotebook: 20,
      ),
    );
    final repo = await LibraryRepository.open(store: store);
    await repo.saveNotebook(note);
    final rows = <Map<String, Object>>[];
    Future<T> measure<T>(String name, Future<T> Function() action) async {
      raw.reset();
      final written = raw.bytesWritten;
      final watch = Stopwatch()..start();
      final result = await action();
      rows.add({
        'phase': name,
        'us': watch.elapsedMicroseconds,
        'reads': raw.reads,
        'batches': raw.batches,
        'readBytes': raw.readBytes,
        'writtenBytes': raw.bytesWritten - written,
      });
      return result;
    }

    final versions = await measure('list', () => repo.noteSnapshots(note.id));
    final version = versions.single;
    final preview = await measure(
      'preview',
      () => repo.noteSnapshotPreview(note.id, version.id),
    );
    final page = await measure(
      'page',
      () => repo.noteSnapshotPage(
        note.id,
        version.id,
        preview.pageIds.first,
        shouldContinue: () => true,
      ),
    );
    expect(page.objects.length, note.pages.first.objects.length);
    await measure(
      'page-again',
      () => repo.noteSnapshotPage(
        note.id,
        version.id,
        preview.pageIds.first,
        shouldContinue: () => true,
      ),
    );
    final ink = InkRenderCache();
    final media = MediaService(repo);
    final inkPage = page.copyWith(
      objects: [
        for (final object in page.objects)
          if (object.type == ObjectType.ink) object,
      ],
    );
    void paint() {
      final recorder = ui.PictureRecorder();
      NotePainter(
        page: inkPage,
        media: media,
        inkCache: ink,
        backgroundEnabled: false,
      ).paint(ui.Canvas(recorder), const ui.Size(420, 594));
      recorder.endRecording().dispose();
    }

    await measure('ink-paint-cold', () async => paint());
    final recordings = ink.batches.recordings;
    await measure('ink-paint-warm', () async => paint());
    expect(ink.batches.recordings, recordings);
    final paintStats = {
      'recordings': recordings,
      'warmHits': ink.batches.hits,
      'retainedSamples': ink.batches.sampleCount,
    };
    ink.dispose();
    media.dispose();
    final copy = await measure(
      'copy',
      () => repo.copyNoteSnapshot(note.id, version.id),
    );
    expect(copy.pages.length, note.pages.length);
    expect(copy.id, isNot(note.id));
    expect(
      copy.pages.first.objects.first.points.map((p) => p.toJson()),
      note.pages.first.objects.first.points.map((p) => p.toJson()),
    );
    final output = {
      'fixture': path == null ? 'synthetic' : 'private-11.5-performance',
      'pages': note.pages.length,
      'objects': note.pages.fold(0, (n, p) => n + p.objects.length),
      'points': note.pages
          .expand((p) => p.objects)
          .fold(0, (n, o) => n + o.points.length),
      'rows': rows,
      'inkCache': paintStats,
    };
    final outputPath =
        Platform.environment['NOTE_SNAPSHOT_METRICS'] ??
        'artifacts/reports/verification/note-snapshots-ui/performance-current.json';
    final outputFile = File(outputPath);
    await outputFile.parent.create(recursive: true);
    await outputFile.writeAsString(
      const JsonEncoder.withIndent('  ').convert(output),
    );
    print(jsonEncode(output));
    await repo.close();
  }, timeout: const Timeout(Duration(minutes: 4)));
}
