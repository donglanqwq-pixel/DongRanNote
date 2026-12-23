import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('actual SDK byte observations remain unknown without authenticated source I/O', () async {
    final sdk = loadNoteSyncSdk(
      packagedLibraryPath: File(
        'third_party/globalsend_sdk/windows/globalsend_sdk.dll',
      ).absolute.path,
    );
    final parent = await Directory('build/tool-temp').absolute
        .create(recursive: true);
    final root = await parent.createTemp('outbound-bytes-');
    final attachments = await Directory('${root.path}/attachments').create();
    final options = NativeBatchOptions(
      databasePath: '${root.path}/journal.sqlite',
      privateAttachmentRoot: attachments.path,
      applicationId: 'note-test',
      spaceId: 'library',
      replicaId: 'source',
      maxRecordBytes: 1024 * 1024,
      maxAttachmentBytes: 8 * 1024 * 1024,
    );
    var store = sdk.openBatchStore(options);
    try {
      expect(store.supportsOutboundByteProgress, true);
      expect(
        store.outboundByteProgress('original', 'target', 'install'),
        isNull,
      );
      store.submit(
        batchId: 'original',
        payload: Uint8List.fromList([1]),
        targets: ['target'],
      );
      final sequence = store.metadataSequence;
      expect(
        store.outboundByteProgress('original', 'target', 'install'),
        isNull,
      );
      expect(store.metadataSequence, sequence);
      expect(
        store.progress('original', 'target')!.stage,
        NativeBatchStage.queued,
      );
      store.close();
      expect(
        () => store.outboundByteProgress('original', 'target', 'install'),
        throwsStateError,
      );
      store = sdk.openBatchStore(options);
      expect(
        store.outboundByteProgress('original', 'target', 'install'),
        isNull,
      );
      expect(store.metadataSequence, sequence);
      expect(
        store.progress('original', 'target')!.stage,
        NativeBatchStage.queued,
      );
    } finally {
      store.close();
      await root.delete(recursive: true);
    }
  }, skip: !Platform.isWindows);
}
