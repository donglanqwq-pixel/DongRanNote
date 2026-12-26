import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';
import 'package:lightweight_notes/platform/note_sync_merge_metadata.dart';

void main() {
  for (final scenario in ['shared', 'missing-side', 'ambiguous']) {
    test('common baseline after merge: $scenario', () async {
      final root = await Directory('build/tool-temp').absolute
          .create(recursive: true);
      final directory = await root.createTemp('shared-baseline-');
      final sdk = loadNoteSyncSdk(
        packagedLibraryPath: File(
          'third_party/globalsend_sdk/windows/globalsend_sdk.dll',
        ).absolute.path,
      );
      final store = sdk.openBatchStore(
        NativeBatchOptions(
          databasePath: '${directory.path}/journal.sqlite',
          privateAttachmentRoot: (await Directory(
            '${directory.path}/assets',
          ).create()).path,
          applicationId: 'note-app',
          spaceId: 'library',
          replicaId: 'right',
          maxRecordBytes: 1024 * 1024,
          maxAttachmentBytes: 1024 * 1024,
        ),
      );
      addTearDown(() async {
        store.close();
        await directory.delete(recursive: true);
      });
      const object = 'notebook/note', catalog = 'library';
      final versions = <String, Map<String, int>>{
        'initial': {'left': 1},
        // The right device never received this pre-merge rename branch.
        'rename': {'left': 2},
        'ink': {'left': 1, 'right': 1},
        'merged': {'left': 3, 'right': 1},
        'missing': {'left': 1, 'right': 2},
        'move': {'left': 4, 'right': scenario == 'ambiguous' ? 2 : 1},
        'write': {'left': 3, 'right': 3},
      };
      void archive(String id, List<String> parents) {
        store.revisionRecord(
          NativeArchivedRevision(
            objectId: object,
            version: versions[id]!,
            contentId: id,
            parents: [for (final parent in parents) versions[parent]!],
            deleted: false,
          ),
          expectedSequence: store.metadataSequence,
        );
      }

      archive('initial', []);
      archive('ink', ['initial']);
      archive('merged', ['rename', 'ink']);
      archive('move', ['merged', if (scenario == 'ambiguous') 'missing']);
      archive('write', ['merged', if (scenario != 'shared') 'missing']);
      if (scenario == 'ambiguous') archive('missing', ['initial']);
      final sdkBaseline = store.revisionCommonBaseline(
        object,
        versions['move']!,
        versions['write']!,
        traversalBudget: 4096,
      );
      expect(sdkBaseline.status, NativeCommonBaselineStatus.incomplete);
      expect(sdkBaseline.budgetExhausted, false);
      expect(sdkBaseline.missingVersions, contains(equals(versions['rename'])));
      store.conflictsOpen(catalog, createIfMissing: true);
      store.conflictsPut(
        catalog,
        'open',
        const NativeConflictMetadata(
          conflictId: 'move-write',
          objectId: object,
          type: 'note-structured',
          localRevision: 'write',
          remoteRevision: 'move',
          sourceDevice: 'left-device',
          timestampMillis: 1,
        ),
        expectedRevision: 0,
        expectedSequence: store.metadataSequence,
      );
      reconcileCoveredNoteConflicts(
        store: store,
        catalogId: catalog,
        heads: {object: 'write'},
      );
      final conflict = store.conflictsList(catalog)!.conflicts.single.metadata;
      expect(conflict.state, NativeConflictState.open);
      expect(conflict.baseRevision, scenario == 'shared' ? 'merged' : isNull);
      final sequence = store.metadataSequence;
      reconcileCoveredNoteConflicts(
        store: store,
        catalogId: catalog,
        heads: {object: 'write'},
      );
      expect(store.metadataSequence, sequence);
    }, skip: !Platform.isWindows);
  }
}
