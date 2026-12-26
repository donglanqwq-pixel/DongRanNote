import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';
import 'package:lightweight_notes/platform/note_sync_merge_metadata.dart';

void main() {
  test(
    'two later joins cover the old pairs, not a genuinely new branch',
    () async {
      final root = await Directory('build/tool-temp').absolute
          .create(recursive: true);
      final dir = await root.createTemp('covered-conflicts-');
      addTearDown(() => dir.delete(recursive: true));
      final sdk = loadNoteSyncSdk(
        packagedLibraryPath: File(
          'third_party/globalsend_sdk/windows/globalsend_sdk.dll',
        ).absolute.path,
      );
      final options = NativeBatchOptions(
        databasePath: '${dir.path}/journal.sqlite',
        privateAttachmentRoot: (await Directory(
          '${dir.path}/assets',
        ).create()).path,
        applicationId: 'note-app',
        spaceId: 'library',
        replicaId: 'desktop',
        maxRecordBytes: 1024 * 1024,
        maxAttachmentBytes: 1024 * 1024,
      );
      var store = sdk.openBatchStore(options);
      addTearDown(() => store.close());
      const object = 'notebook/demo';
      const catalog = 'conflicts';
      final versions = <String, Map<String, int>>{};
      void archive(String id, int desktop, int mobile, List<String> parents) {
        final version = versions[id] = {
          'desktop': desktop,
          if (mobile != 0) 'mobile': mobile,
        };
        store.revisionRecord(
          NativeArchivedRevision(
            objectId: object,
            version: version,
            contentId: id,
            parents: parents.map((p) => versions[p]!).toList(),
            deleted: false,
          ),
          expectedSequence: store.metadataSequence,
        );
      }

      void conflict(int i, {String type = 'note-structured'}) {
        store.conflictsPut(
          catalog,
          'opened-$type-$i',
          NativeConflictMetadata(
            conflictId: '$type-$i',
            objectId: object,
            type: type,
            localRevision: 'local',
            remoteRevision: 'phone-$i',
            sourceDevice: 'phone',
            timestampMillis: 100 - i,
          ),
          expectedRevision: 0,
          expectedSequence: store.metadataSequence,
        );
      }

      Set<String> unresolved(String head) {
        reconcileCoveredNoteConflicts(
          store: store,
          catalogId: catalog,
          heads: {object: head},
        );
        return {
          for (final c in store.conflictsList(catalog)!.conflicts)
            if (c.metadata.state == NativeConflictState.open)
              c.metadata.conflictId,
        };
      }

      store.conflictsOpen(catalog, createIfMissing: true);
      archive('base', 1, 0, []);
      archive('local', 5, 0, ['base']);
      versions['phone-3'] = {'desktop': 1, 'mobile': 3};
      archive('phone-4', 1, 4, ['phone-3']);
      conflict(4);
      expect(unresolved('local'), {'note-structured-4'});
      expect(
        store.conflictsList(catalog)!.conflicts.single.metadata.baseRevision,
        isNull,
      );
      for (var i = 1; i <= 5; i++) {
        if (i == 4) continue;
        archive('phone-$i', 1, i, [if (i == 1) 'base' else 'phone-${i - 1}']);
        conflict(i);
      }
      conflict(1, type: 'note-library-topology');
      expect(unresolved('local'), hasLength(6));
      final recovered = store
          .conflictsList(catalog)!
          .conflicts
          .singleWhere((c) => c.metadata.conflictId == 'note-structured-4');
      expect(recovered.metadata.baseRevision, 'base');
      expect(unresolved('missing'), hasLength(6));
      archive('first', 6, 2, ['local', 'phone-2']);
      expect(unresolved('first'), {
        'note-structured-3',
        'note-structured-4',
        'note-structured-5',
        'note-library-topology-1',
      });
      archive('joined', 7, 4, ['phone-4', 'first']);
      const remaining = {'note-structured-5', 'note-library-topology-1'};
      expect(unresolved('joined'), remaining);
      final sequence = store.metadataSequence;
      store.close();
      store = sdk.openBatchStore(options);
      expect(unresolved('joined'), remaining);
      expect(store.metadataSequence, sequence);
      expect(store.conflictsList(catalog)!.conflicts, hasLength(6));
    },
    skip: !Platform.isWindows,
  );
}
