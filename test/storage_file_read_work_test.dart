import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/platform/storage_io.dart';

final class _BlobReads extends IOOverrides {
  _BlobReads(this.path);
  final String path;
  int reads = 0, bytes = 0;

  @override
  File createFile(String path) {
    final file = super.createFile(path);
    return path.replaceAll('\\', '/') == this.path.replaceAll('\\', '/')
        ? _CountedFile(file, this)
        : file;
  }
}

class _CountedFile implements File {
  _CountedFile(this.file, this.counter);
  final File file;
  final _BlobReads counter;

  @override
  Future<Uint8List> readAsBytes() async {
    final bytes = await file.readAsBytes();
    counter.reads++;
    counter.bytes += bytes.length;
    return bytes;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test(
    'batch aliases read and verify a standalone blob once with owned outputs',
    () async {
      final parent = await Directory('build/tool-temp/storage-read-work')
          .create(recursive: true);
      final directory = await parent.createTemp('case-');
      final store = await FileKeyValueStore.open(directory);
      try {
        final source = Uint8List(1024 * 1024)..[17] = 91;
        await store.commit({for (var i = 0; i < 12; i++) 'alias/$i': source});
        final blob = (await Directory(
          '${store.directory.path}/blobs',
        ).list().toList()).whereType<File>().single;
        final counter = _BlobReads(blob.path);
        final values = await IOOverrides.runWithIOOverrides(
          () => store.readMany([
            'missing',
            for (var i = 0; i < 12; i++) 'alias/$i',
          ]),
          counter,
        );
        expect(values.keys.first, 'missing');
        expect(values['missing'], isNull);
        expect(counter.reads, 1);
        expect(counter.bytes, source.length);
        values['alias/0']![17] = 0;
        for (var i = 1; i < 12; i++) {
          expect(values['alias/$i'], source);
        }
        expect(await store.read('alias/0'), source);
      } finally {
        await store.close();
        await directory.delete(recursive: true);
      }
    },
  );
}
