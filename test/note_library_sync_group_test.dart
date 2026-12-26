import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/note_sync_commit.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';
import 'package:lightweight_notes/platform/note_sync_business.dart';
import 'package:lightweight_notes/platform/storage_io.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final intermediate in [false, true]) {
    test(
      'atomic trash with concurrent folder rename; intermediatePrepare=$intermediate',
      () async {
        final parent = Directory('build/tool-temp').absolute;
        await parent.create(recursive: true);
        final root = await parent.createTemp('review-outgoing-');
        Future<LibraryRepository> open(String n) async =>
            LibraryRepository.openCatalog(
              store: await PageBlockStore.open(
                await FileKeyValueStore.open(Directory('${root.path}/$n')),
              ),
            );
        var s = await open('s');
        final r = await open('r');
        final sdk = loadNoteSyncSdk(
          packagedLibraryPath: File(
            'third_party/globalsend_sdk/windows/globalsend_sdk.dll',
          ).absolute.path,
        );
        NoteSyncBusiness owner() => NoteSyncBusiness(
          repository: s,
          sdk: sdk,
          replicaId: 'source',
          applicationId: 'note-app',
          spaceId: 'library',
        );
        var source = owner();
        final target = NoteSyncBusiness(
          repository: r,
          sdk: sdk,
          replicaId: 'target',
          applicationId: 'note-app',
          spaceId: 'library',
        );
        var batch = 0;
        Future<void> deliver(NoteLibraryPreparedOutgoing p) async {
          final msg = p.message();
          await target.apply(
            NoteSyncIncomingBatch(
              key: NoteSyncCommitKey(
                applicationId: 'note-app',
                spaceId: 'library',
                replicaId: 'target',
                businessEpoch: await target.currentEpoch(),
                sourceReplicaId: 'source',
                batchId: 'batch${++batch}',
                contentDigest: Uint8List.fromList(List.filled(32, batch)),
              ),
              sourceDeviceId: 'source-device',
              payload: msg.encode(),
              attachments: p.attachments(msg),
            ),
          );
        }

        try {
          final f = await s.createFolder('folder');
          await s.saveNotebook(
            Notebook(
              id: 'n',
              title: 'note',
              folderId: f.id,
              pages: [NotePage(id: 'p')],
            ),
          );
          await deliver(await source.withPreparedLibrary((p) async => p));
          await s.trashLibraryItems(folderIds: [f.id]);
          if (intermediate) {
            await expectLater(
              source.withPreparedLibrary<void>((p) async {
                throw StateError('SDK admission unavailable');
              }),
              throwsStateError,
            );
            await s.close();
            s = await open('s');
            source = owner();
          }
          await s.renameFolder(f.id, 'source renamed');
          await r.renameFolder(f.id, 'receiver concurrent renamed');
          final outgoing = await source.withPreparedLibrary((p) async => p);
          expect(outgoing.message().transactions, hasLength(1));
          expect(
            outgoing.message().transactions.single.notebooks,
            hasLength(1),
          );
          expect(outgoing.message().transactions.single.folders, hasLength(1));
          await deliver(outgoing);
          expect(r.folder(f.id)!.name, 'receiver concurrent renamed');
          expect(
            r.catalogEntry('n')!.deletedAt,
            isNull,
            reason: 'related trash must retain both members when folder is concurrent',
          );
        } finally {
          await s.close();
          await r.close();
          if (root.parent.path != parent.path) {
            throw StateError('Unsafe cleanup');
          }
          await root.delete(recursive: true);
        }
      },
      skip: !Platform.isWindows,
    );
  }
}
