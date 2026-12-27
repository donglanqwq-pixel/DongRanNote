import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/note_sync_message.dart';
import 'package:lightweight_notes/data/note_sync_projection.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/core/models.dart';

import 'note_sync_projection_test.dart' as fixtures;

void main() {
  test('JSON embedding retains the existing delete wire bytes', () {
    final message = NoteSyncMessage.delete(
      noteId: 'note',
      revisionId: 'r',
      version: {'z': 2, 'a': 1},
      parents: [
        {'b': 1},
      ],
    );
    const wire =
        '{"format":"dongrannote.sync","schemaVersion":1,"kind":"delete","noteId":"note","revisionId":"r","baseRevisionId":null,"version":{"a":1,"z":2},"parents":[{"b":1}],"upserts":[],"removed":[]}';
    expect(
      message.encode(),
      encodeJson(decodeJsonMap(Uint8List.fromList(wire.codeUnits))),
    );
    expect(
      NoteSyncMessage.fromJson(message.toJson()).encode(),
      message.encode(),
    );
  });
  NoteSyncProjection project(Notebook note) =>
      NoteSyncProjection.fromSnapshot(fixtures.snapshot(note));
  test('snapshot preserves Chinese, identities and complete ink samples', () {
    final note = fixtures.fixture();
    final message = NoteSyncMessage.snapshot(
      projection: project(note),
      revisionId: 'r1',
      version: {'b': 2, 'a': 1},
    );
    final decoded = NoteSyncMessage.decode(message.encode());
    expect(decoded.encode(), message.encode());
    expect(
      decoded.materialize().toSnapshot().notebooks.single.toJson(),
      note.toJson(),
    );
    expect(() => decoded.version['x'] = 1, throwsUnsupportedError);
    expect(decoded.upserts.clear, throwsUnsupportedError);
    expect(() => decoded.upserts.values.first[0] = 0, throwsUnsupportedError);
    expect(decoded.outgoingAttachments.clear, throwsUnsupportedError);
  });
  test('delta transmits only edited object and requires exact baseline', () {
    final note = fixtures.fixture();
    final next = note.copyWith(
      pages: [
        note.pages.first.copyWith(
          objects: [
            note.pages.first.objects.first,
            note.pages.first.objects.last.copyWith(text: '中文更新'),
          ],
        ),
        ...note.pages.skip(1),
      ],
    );
    final base = project(note);
    final decoded = NoteSyncMessage.decode(
      NoteSyncMessage.delta(
        base: base,
        next: project(next),
        baseRevisionId: 'r1',
        baseVersion: {'device': 1},
        revisionId: 'r2',
        version: {'device': 2},
      ).encode(),
    );
    expect(decoded.upserts.keys.single.id, 'text');
    expect(decoded.parents, [
      {'device': 1},
    ]);
    expect(
      () => decoded.materialize(),
      throwsA(isA<NoteSyncBaseMissingException>()),
    );
    expect(
      () => decoded.materialize(base: base, actualBaseRevisionId: 'wrong'),
      throwsA(isA<NoteSyncBaseMissingException>()),
    );
    expect(
      decoded
          .materialize(base: base, actualBaseRevisionId: 'r1')
          .toSnapshot()
          .notebooks
          .single
          .toJson(),
      next.toJson(),
    );
  });
  test('page and object deletion removes obsolete records', () {
    final note = fixtures.fixture();
    final next = note.copyWith(
      pages: [
        note.pages.first.copyWith(objects: [note.pages.first.objects.first]),
      ],
    );
    final base = project(note);
    final message = NoteSyncMessage.delta(
      base: base,
      next: project(next),
      baseRevisionId: 'r1',
      baseVersion: {'device': 1},
      revisionId: 'r2',
      version: {},
    );
    expect(
      message.removed.map((e) => e.id),
      containsAll(['text', 'page2', 'ink2', 'tail']),
    );
    expect(
      message
          .materialize(base: base, actualBaseRevisionId: 'r1')
          .toSnapshot()
          .notebooks
          .single
          .toJson(),
      next.toJson(),
    );
  });
  test(
    'attachments stay out of payload and unchanged ink stays out of delta',
    () async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      addTearDown(repo.close);
      final bytes = Uint8List.fromList([9, 8, 7]);
      final asset = await repo.putAsset(bytes, filename: '中文.png');
      final note = fixtures.fixture();
      final imageNote = note.copyWith(
        pages: [
          note.pages.first.copyWith(
            objects: [
              ...note.pages.first.objects,
              NoteObject(
                id: 'image',
                type: ObjectType.image,
                assetId: asset.id,
              ),
            ],
          ),
          ...note.pages.skip(1),
        ],
      );
      final next = NoteSyncProjection.fromSnapshot(
        LibrarySnapshot(
          notebooks: [imageNote],
          folders: [],
          settings: {},
          assets: {asset.id: asset},
          assetBytes: {asset.id: bytes},
        ),
      );
      final snapshot = NoteSyncMessage.snapshot(
        projection: next,
        revisionId: 'r1',
        version: {},
      );
      final received = NoteSyncMessage.decode(snapshot.encode());
      expect(received.outgoingAttachments, isEmpty);
      expect(() => received.materialize(), throwsFormatException);
      expect(
        received
            .materialize(receivedAttachments: snapshot.outgoingAttachments)
            .attachments[asset.id],
        bytes,
      );
      final delta = NoteSyncMessage.delta(
        base: project(note),
        next: next,
        baseRevisionId: 'r0',
        baseVersion: {},
        revisionId: 'r1',
        version: {},
      );
      expect(delta.outgoingAttachments[asset.id], bytes);
      bytes[0] = 0;
      expect(delta.outgoingAttachments[asset.id]!.first, 9);
      expect(delta.upserts.clear, throwsUnsupportedError);
      expect(() => delta.upserts.values.first[0] = 0, throwsUnsupportedError);
      expect(delta.outgoingAttachments.clear, throwsUnsupportedError);
      expect(
        () => delta.outgoingAttachments[asset.id]![0] = 0,
        throwsUnsupportedError,
      );
      expect(delta.upserts.keys.any((e) => e.id == 'ink1'), isFalse);
      final reverse = NoteSyncMessage.delta(
        base: next,
        next: project(note),
        baseRevisionId: 'r1',
        baseVersion: {'device': 1},
        revisionId: 'r2',
        version: {},
      );
      expect(
        reverse.materialize(base: next, actualBaseRevisionId: 'r1').attachments,
        isEmpty,
      );
    },
  );
  test('malformed envelope, duplicates and overlapping addresses rejected', () {
    final message = NoteSyncMessage.snapshot(
      projection: project(fixtures.fixture()),
      revisionId: 'r1',
      version: {},
    );
    void rejects(void Function(Map<String, dynamic>) edit) {
      final json = decodeJsonMap(message.encode());
      edit(json);
      expect(
        () => NoteSyncMessage.decode(encodeJson(json)),
        throwsFormatException,
      );
    }

    rejects((j) => j['schemaVersion'] = 2);
    rejects((j) => j['kind'] = 'unknown');
    rejects((j) => j['version'] = {'d': -1});
    rejects((j) => j['version'] = {'d': 1.5});
    rejects((j) => (j['upserts'] as List).add((j['upserts'] as List).first));
    rejects((j) {
      j['kind'] = 'delta';
      j['baseRevisionId'] = 'r0';
      j['removed'] = [
        Map<String, dynamic>.from((j['upserts'] as List).first as Map)
          ..remove('data'),
      ];
    });
  });
  test('extra record, wrong identity and wrong parent are rejected', () {
    final base = project(fixtures.fixture());
    final extra = (
      kind: NoteSyncRecordKind.object,
      parentId: 'page1',
      id: 'extra',
    );
    expect(
      () => NoteSyncProjection.fromRecords(
        noteId: base.noteId,
        records: {
          ...base.records,
          extra: encodeJson(
            NoteObject(id: 'extra', type: ObjectType.text).toJson(),
          ),
        },
        attachments: {},
      ),
      throwsFormatException,
    );
    final key = base.records.keys.firstWhere((e) => e.id == 'text');
    final wrong = {...base.records}..remove(key);
    wrong[(kind: key.kind, parentId: 'page2', id: key.id)] = base.records[key]!;
    expect(
      () => NoteSyncProjection.fromRecords(
        noteId: base.noteId,
        records: wrong,
        attachments: {},
      ),
      throwsFormatException,
    );
    expect(
      () => NoteSyncProjection.fromRecords(
        noteId: base.noteId,
        records: {
          ...base.records,
          key: encodeJson({'id': 'wrong'}),
        },
        attachments: {},
      ),
      throwsFormatException,
    );
  });
  test('delete is explicit and cannot materialize', () {
    final message = NoteSyncMessage.decode(
      NoteSyncMessage.delete(
        noteId: 'note',
        revisionId: 'deleted',
        version: {},
      ).encode(),
    );
    expect(message.kind, NoteSyncMessageKind.delete);
    expect(message.upserts, isEmpty);
    expect(message.outgoingAttachments, isEmpty);
    expect(() => message.materialize(), throwsStateError);
  });
  test('version counts are JSON-safe integers in constructors and decode', () {
    const maximum = 9007199254740991;
    final message = NoteSyncMessage.delete(
      noteId: 'note',
      revisionId: 'r',
      version: {'zero': 0, 'max': maximum},
    );
    expect(NoteSyncMessage.decode(message.encode()).version, message.version);
    for (final invalid in [-1, maximum + 1]) {
      expect(
        () => NoteSyncMessage.delete(
          noteId: 'note',
          revisionId: 'r',
          version: {'d': invalid},
        ),
        throwsFormatException,
      );
      final json = decodeJsonMap(message.encode())
        ..['version'] = {'d': invalid};
      expect(
        () => NoteSyncMessage.decode(encodeJson(json)),
        throwsFormatException,
      );
    }
  });
  test('unknown or missing root and address fields are incompatible', () {
    final base = project(fixtures.fixture());
    final next = project(
      fixtures.fixture().copyWith(pages: [fixtures.fixture().pages.first]),
    );
    final message = NoteSyncMessage.delta(
      base: base,
      next: next,
      baseRevisionId: 'r0',
      baseVersion: {},
      revisionId: 'r1',
      version: {},
    );
    for (final target in ['root', 'upserts', 'removed']) {
      for (final unknown in [true, false]) {
        final json = decodeJsonMap(message.encode());
        final Map entry = target == 'root'
            ? json
            : (json[target] as List).first as Map;
        if (unknown) {
          entry['futureField'] = true;
        } else {
          entry.remove(target == 'root' ? 'baseRevisionId' : 'parentId');
        }
        expect(
          () => NoteSyncMessage.decode(encodeJson(json)),
          throwsFormatException,
          reason: '$target unknown=$unknown',
        );
      }
    }
  });
  test('multiple parents are canonical, deeply owned and roundtrip', () {
    final first = {'z': 1, 'a': 2};
    final second = {'b': 3};
    final parents = [first, second];
    final projection = project(fixtures.fixture());
    final message = NoteSyncMessage.snapshot(
      projection: projection,
      revisionId: 'merge',
      version: {'z': 2},
      parents: parents,
    );
    final encoded = message.encode();
    final reordered = NoteSyncMessage.snapshot(
      projection: projection,
      revisionId: 'merge',
      version: {'z': 2},
      parents: [
        {'b': 3},
        {'a': 2, 'z': 1},
      ],
    );
    expect(reordered.encode(), encoded);
    first['a'] = 9;
    parents.clear();
    expect(message.encode(), encoded);
    final decoded = NoteSyncMessage.decode(encoded);
    expect(decoded.parents, [
      {'a': 2, 'z': 1},
      {'b': 3},
    ]);
    expect(decoded.encode(), encoded);
    expect(() => decoded.parents.clear(), throwsUnsupportedError);
    expect(() => decoded.parents.first['a'] = 4, throwsUnsupportedError);
    final deleted = NoteSyncMessage.delete(
      noteId: 'note',
      revisionId: 'delete',
      version: {},
      parents: decoded.parents,
    );
    expect(NoteSyncMessage.decode(deleted.encode()).parents, decoded.parents);
  });
  test('parents reject invalid vectors, duplicates and missing field', () {
    final message = NoteSyncMessage.delete(
      noteId: 'note',
      revisionId: 'r',
      version: {},
    );
    for (final invalid in <Object?>[
      null,
      {},
      [null],
      [
        {'': 1},
      ],
      [
        {'d': -1},
      ],
      [
        {'d': 1.5},
      ],
      [
        {'d': 9007199254740992},
      ],
      [
        {'d': '1'},
      ],
      [
        {'a': 1, 'b': 2},
        {'b': 2, 'a': 1},
      ],
    ]) {
      final json = decodeJsonMap(message.encode())..['parents'] = invalid;
      expect(
        () => NoteSyncMessage.decode(encodeJson(json)),
        throwsFormatException,
      );
    }
    final missing = decodeJsonMap(message.encode())..remove('parents');
    expect(
      () => NoteSyncMessage.decode(encodeJson(missing)),
      throwsFormatException,
    );
    for (final invalid in <List<Map<String, int>>>[
      [
        {'d': 9007199254740992},
      ],
      [
        {'': 0},
      ],
      [
        {'d': 1},
        {'d': 1},
      ],
    ]) {
      expect(
        () => NoteSyncMessage.delete(
          noteId: 'note',
          revisionId: 'r',
          version: {},
          parents: invalid,
        ),
        throwsFormatException,
      );
    }
    final boundary = NoteSyncMessage.delete(
      noteId: 'note',
      revisionId: 'r',
      version: {},
      parents: [
        {'zero': 0, 'max': 9007199254740991},
      ],
    );
    expect(NoteSyncMessage.decode(boundary.encode()).parents, boundary.parents);
  });
}
