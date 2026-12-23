import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/page_record_codec.dart';
import 'package:lightweight_notes/data/library_repository.dart';

import 'support/page_record_fixture.dart';

void main() {
  final json = {
    'id': '页面',
    'points': [
      [1.125, 2.875, 3.0],
    ],
    'text': '冬闲',
  };
  final raw = encodeJson(json);
  test(
    'repository reads mixed records without migrating and still writes raw',
    () async {
      final store = MemoryKeyValueStore();
      final repository = await LibraryRepository.open(store: store);
      final a = await repository.createNotebook('A');
      await repository.createNotebook('B');
      final pageKey = 'page/${a.id}/${a.pages.first.id}';
      final original = (await store.read(pageKey))!;
      await store.commit({pageKey: envelope(original)});
      final commits = store.commitCount;
      final reopened = await LibraryRepository.open(store: store);
      expect(store.commitCount, commits);
      expect(reopened.notebooks.length, 2);
      expect((await reopened.checkIntegrity()).errors, isEmpty);
      final note = reopened.notebook(a.id)!;
      await reopened.saveNotebook(
        note.copyWith(pages: [note.pages.first.copyWith(width: 777)]),
      );
      expect(
        (await store.read(pageKey))!.first,
        123,
      ); // '{', no new envelope writes.
      final durable = (await store.read(pageKey))!;
      store.failNextCommit = true;
      await expectLater(
        reopened.saveNotebook(
          note.copyWith(pages: [note.pages.first.copyWith(width: 888)]),
        ),
        throwsStateError,
      );
      expect(await store.read(pageKey), durable);
    },
  );
  test('Web policy refuses gzip before inflation and keeps raw compatible', () {
    expect(
      () => decodePageRecord(envelope(raw), allowCompressed: false),
      throwsFormatException,
    );
    expect(decodePageRecord(raw, allowCompressed: false), json);
    expect(
      decodePageRecord(envelope(raw, codec: 0), allowCompressed: false),
      json,
    );
  });
  test(
    'native asynchronous decoder preserves values and rejects oversized gzip',
    () async {
      expect(await decodePageRecordAsync(envelope(raw)), json);
      await expectLater(
        decodePageRecordAsync(envelope(raw), maxDecodedBytes: 1),
        throwsFormatException,
      );
    },
  );
  test('legacy and both envelope codecs preserve exact JSON values', () {
    for (final bytes in [raw, envelope(raw, codec: 0), envelope(raw)]) {
      expect(decodePageRecord(bytes), json);
    }
  });
  test('unsupported version codec reserved bytes and corruption reject', () {
    for (final offset in [8, 9, 10, 11, 16, 48]) {
      final bytes = envelope(raw);
      bytes[offset] = 255;
      expect(() => decodePageRecord(bytes), throwsFormatException);
    }
    final bytes = envelope(raw);
    for (final length in [8, 20, 47, bytes.length - 1]) {
      expect(
        () => decodePageRecord(Uint8List.sublistView(bytes, 0, length)),
        throwsFormatException,
      );
    }
  });
  test('declared and actual inflated limits checked before accepting data', () {
    final bytes = envelope(encodeJson({'text': 'a' * 100000}));
    expect(
      () => decodePageRecord(bytes, maxDecodedBytes: 100),
      throwsFormatException,
    );
    ByteData.sublistView(bytes).setUint32(12, 20, Endian.big);
    expect(() => decodePageRecord(bytes), throwsFormatException);
    final short = envelope(raw, codec: 0);
    ByteData.sublistView(short).setUint32(12, raw.length + 1, Endian.big);
    expect(() => decodePageRecord(short), throwsFormatException);
  });
}
