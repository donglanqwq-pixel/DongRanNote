import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';

Future<LibraryRepository> fixture() async {
  final repository = await LibraryRepository.open(store: MemoryKeyValueStore());
  final folder = await repository.createFolder('课程');
  final asset = await repository.putAsset(
    Uint8List.fromList([1, 2, 3, 4, 5]),
    filename: 'original.png',
    mimeType: 'image/png',
  );
  await repository.saveNotebook(
    Notebook(
      id: 'note_1',
      title: '混合笔记',
      folderId: folder.id,
      favorite: true,
      pages: [
        NotePage(
          id: 'page_1',
          width: 700,
          height: 500,
          background: const PageBackground(kind: BackgroundKind.grid),
          objects: [
            NoteObject(
              id: 'image_1',
              type: ObjectType.image,
              assetId: asset.id,
              crop: const Rect.fromLTWH(.1, .2, .5, .6),
              groupId: 'group_1',
              rotation: .7,
            ),
            NoteObject(
              id: 'text_1',
              type: ObjectType.text,
              text: '可编辑中文',
              groupId: 'group_1',
            ),
            NoteObject(
              id: 'ink_1',
              type: ObjectType.ink,
              points: [
                const InkPoint(1, 2, pressure: .2),
                const InkPoint(30, 40, pressure: .8),
              ],
            ),
          ],
        ),
      ],
    ),
  );
  await repository.saveSettings({
    'fingerTool': 'lasso',
    'brushPresets': [const BrushPreset().toJson()],
  });
  return repository;
}

Uint8List rewriteZip(Uint8List bytes, String path, List<int> replacement) {
  final input = ZipDecoder().decodeBytes(bytes);
  final output = Archive();
  for (final file in input) {
    final content = file.name == path ? replacement : file.content as List<int>;
    output.addFile(ArchiveFile(file.name, content.length, content));
  }
  return Uint8List.fromList(ZipEncoder().encode(output));
}

Uint8List rewriteCoherentZip(
  Uint8List bytes,
  String path,
  List<int> replacement,
) {
  final input = ZipDecoder().decodeBytes(bytes);
  final files = {
    for (final file in input) file.name: Uint8List.fromList(file.content),
  };
  files[path] = Uint8List.fromList(replacement);
  final manifest = decodeJsonMap(files['manifest.json']!);
  (manifest['files'] as Map)[path] = {
    'size': replacement.length,
    'sha256': sha256.convert(replacement).toString(),
  };
  files['manifest.json'] = encodeJson(manifest);
  final output = Archive();
  for (final entry in files.entries) {
    output.addFile(ArchiveFile(entry.key, entry.value.length, entry.value));
  }
  return Uint8List.fromList(ZipEncoder().encode(output));
}

void main() {
  test(
    'native round trip keeps crop, original resource and editable objects',
    () async {
      final source = await fixture();
      final bytes = await source.exportNative('note_1');
      final destination = await LibraryRepository.open(
        store: MemoryKeyValueStore(),
      );
      final imported = await destination.importNative(bytes);
      expect(imported.id, isNot('note_1'));
      expect(imported.folderId, isNull);
      expect(imported.pages.single.width, 700);
      final image = imported.pages.single.objects.first;
      expect(image.crop, const Rect.fromLTWH(.1, .2, .5, .6));
      expect(image.rotation, .7);
      expect(imported.pages.single.objects[1].text, '可编辑中文');
      expect(imported.pages.single.objects[2].points.last.pressure, .8);
      expect(
        await destination.readAsset(image.assetId!),
        orderedEquals([1, 2, 3, 4, 5]),
      );
      expect(image.groupId, imported.pages.single.objects[1].groupId);
      expect(image.groupId, isNot('group_1'));
    },
  );

  test(
    'full backup preserves folder tree, settings, favorites and trash',
    () async {
      final source = await fixture();
      final trash = await source.createNotebook('回收站');
      await source.trashNotebooks([trash.id]);
      final bytes = await source.exportBackup();
      final target = await LibraryRepository.open(store: MemoryKeyValueStore());
      final summary = await target.restoreBackup(bytes, replace: true);
      expect(summary.noteCount, 2);
      expect(target.settings['fingerTool'], 'lasso');
      expect(target.folders.single.name, '课程');
      expect(target.notebook('note_1')!.favorite, isTrue);
      expect(target.notebook('note_1')!.folderId, target.folders.single.id);
      expect(target.notebook(trash.id)!.deletedAt, isNotNull);
    },
  );

  test(
    'merging the same backup twice remaps all IDs and deduplicates resources',
    () async {
      final source = await fixture();
      final bytes = await source.exportBackup();
      await source.restoreBackup(bytes);
      await source.restoreBackup(bytes);
      expect(source.notebooks.length, 3);
      expect(source.assets.length, 1);
      expect(source.folders.length, 3);
      final ids = <String>[];
      for (final note in source.notebooks) {
        ids.add(note.id);
        for (final page in note.pages) {
          ids.add(page.id);
          ids.addAll(page.objects.map((o) => o.id));
        }
      }
      expect(ids.toSet().length, ids.length);
      for (final note in source.notebooks) {
        expect(source.folder(note.folderId!), isNotNull);
        expect(
          await source.readAsset(note.pages.first.objects.first.assetId!),
          isNotNull,
        );
      }
    },
  );

  test(
    'replace is atomic and pre-restore recovery remains available',
    () async {
      final source = await fixture();
      final incoming = await source.exportBackup();
      final target = await LibraryRepository.open(store: MemoryKeyValueStore());
      final old = await target.createNotebook('原有数据');
      await target.restoreBackup(incoming, replace: true);
      expect(target.notebook(old.id), isNull);
      expect(target.hasRecoveryBackup, isTrue);
      await target.restorePreviousBackup();
      expect(target.notebooks.single.id, old.id);
      await target.restorePreviousBackup();
      expect(target.notebook('note_1'), isNotNull);
    },
  );

  test('failed restore commit leaves all existing data intact', () async {
    final incoming = await (await fixture()).exportBackup();
    final store = MemoryKeyValueStore();
    final target = await LibraryRepository.open(store: store);
    final old = await target.createNotebook('原有数据');
    store.failNextCommit = true;
    await expectLater(
      target.restoreBackup(incoming, replace: true),
      throwsStateError,
    );
    expect(target.notebooks.single.id, old.id);
    final reopened = await LibraryRepository.open(store: store);
    expect(reopened.notebooks.single.id, old.id);
  });

  test('modified payload with unchanged manifest is rejected', () async {
    final bytes = await (await fixture()).exportBackup();
    final bad = rewriteZip(bytes, 'notebooks/note_1.json', utf8.encode('{}'));
    expect(() => const SafeArchiveCodec().decode(bad), throwsFormatException);
  });

  test(
    'path traversal, absolute paths, repeated entries and symlinks rejected',
    () {
      for (final path in [
        '../outside',
        '/etc/passwd',
        'assets/../bad',
        'assets/a\\b',
      ]) {
        final archive = Archive()..addFile(ArchiveFile(path, 2, [1, 2]));
        expect(
          () => const SafeArchiveCodec().decode(
            Uint8List.fromList(ZipEncoder().encode(archive)),
          ),
          throwsFormatException,
        );
      }
      final duplicate = Archive()
        ..addFile(ArchiveFile('manifest.json', 2, [1, 2]))
        ..addFile(ArchiveFile('manifest.json', 3, [1, 2, 3]));
      expect(
        () => const SafeArchiveCodec().decode(
          Uint8List.fromList(ZipEncoder().encode(duplicate)),
        ),
        throwsFormatException,
      );
    },
  );

  test('expansion limits reject before content decode', () async {
    final bytes = await (await fixture()).exportBackup();
    const tiny = SafeArchiveCodec(limits: ArchiveLimits(maxExpandedBytes: 50));
    expect(() => tiny.decode(bytes), throwsFormatException);
    final bomb = Archive()
      ..addFile(ArchiveFile('manifest.json', 1 << 20, Uint8List(1 << 20)));
    expect(
      () =>
          const SafeArchiveCodec(limits: ArchiveLimits(maxExpansionRatio: 10))
              .decode(Uint8List.fromList(ZipEncoder().encode(bomb))),
      throwsFormatException,
    );
  });

  test(
    'coherent hashes do not bypass settings and resource-reference validation',
    () async {
      final bytes = await (await fixture()).exportBackup();
      final files = ZipDecoder().decodeBytes(bytes);
      final library = decodeJsonMap(files.findFile('library.json')!.content);
      (library['settings'] as Map)['snapStep'] = 'fifteen';
      final malformed = rewriteCoherentZip(
        bytes,
        'library.json',
        encodeJson(library),
      );
      expect(
        () => const SafeArchiveCodec().decode(malformed),
        throwsFormatException,
      );
      final note = decodeJsonMap(
        files.findFile('notebooks/note_1.json')!.content,
      );
      (((note['pages'] as List).first as Map)['objects'] as List)
              .first['assetId'] =
          'missing';
      final missing = rewriteCoherentZip(
        bytes,
        'notebooks/note_1.json',
        encodeJson(note),
      );
      expect(
        () => const SafeArchiveCodec().decode(missing),
        throwsFormatException,
      );
    },
  );

  test(
    'central-directory duplicate names and symlinks are rejected explicitly',
    () {
      final archive = Archive()
        ..addFile(ArchiveFile('manifest.json', 2, [1, 2]))
        ..addFile(ArchiveFile('assets/a', 2, [1, 2]))
        ..addFile(ArchiveFile('assets/b', 2, [1, 2]));
      final encoded = Uint8List.fromList(ZipEncoder().encode(archive));
      final from = ascii.encode('assets/b'), to = ascii.encode('assets/a');
      for (var i = 0; i + from.length <= encoded.length; i++) {
        if (List.generate(
          from.length,
          (j) => encoded[i + j] == from[j],
        ).every((b) => b)) {
          encoded.setRange(i, i + to.length, to);
        }
      }
      expect(
        () => const SafeArchiveCodec().decode(encoded),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'duplicate path error',
            contains('重复'),
          ),
        ),
      );
      final links = Archive()
        ..addFile(ArchiveFile('manifest.json', 2, [1, 2]))
        ..addFile(ArchiveFile.symlink('assets/a', '../outside'));
      expect(
        () => const SafeArchiveCodec().decode(
          Uint8List.fromList(ZipEncoder().encode(links)),
        ),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'symlink error',
            contains('链接'),
          ),
        ),
      );
    },
  );

  test(
    'lying uncompressed sizes cannot inflate beyond their declared bound',
    () {
      final archive = Archive()
        ..addFile(ArchiveFile('manifest.json', 100000, Uint8List(100000)));
      final encoded = Uint8List.fromList(ZipEncoder().encode(archive));
      final data = ByteData.sublistView(encoded);
      for (var i = 0; i + 46 <= encoded.length; i++) {
        final signature = data.getUint32(i, Endian.little);
        if (signature == 0x04034b50) data.setUint32(i + 22, 64, Endian.little);
        if (signature == 0x02014b50) data.setUint32(i + 24, 64, Endian.little);
      }
      expect(
        () => const SafeArchiveCodec().decode(encoded),
        throwsFormatException,
      );
    },
  );

  test('truncated archives and wrong exchange kind fail safely', () async {
    final source = await fixture();
    final bytes = await source.exportNative('note_1');
    expect(
      () => const SafeArchiveCodec().decode(bytes, expectBackup: true),
      throwsFormatException,
    );
    expect(
      () => const SafeArchiveCodec().decode(bytes.sublist(0, bytes.length - 5)),
      throwsFormatException,
    );
    expect(
      () => const SafeArchiveCodec().decode(Uint8List(0)),
      throwsFormatException,
    );
  });

  test('encoder never produces an archive rejected by its own entry or ratio limits', () async {
    final source = await fixture();
    final snapshot = const SafeArchiveCodec()
        .decode(await source.exportBackup())
        .snapshot;
    const limited = SafeArchiveCodec(
      limits: ArchiveLimits(maxExpansionRatio: 2),
    );
    final encoded = limited.encode(snapshot, backup: true);
    expect(
      limited.decode(encoded).summary.noteCount,
      snapshot.notebooks.length,
    );
    const fewEntries = SafeArchiveCodec(limits: ArchiveLimits(maxEntries: 2));
    expect(
      () => fewEntries.encode(snapshot, backup: true),
      throwsFormatException,
    );
  });
}
