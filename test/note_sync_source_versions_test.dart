import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/note_sync_commit.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';
import 'package:lightweight_notes/platform/note_sync_business.dart';
import 'package:lightweight_notes/platform/note_sync_business_port.dart';
import 'package:lightweight_notes/platform/note_sync_outbox.dart';
import 'package:lightweight_notes/platform/note_sync_source_versions.dart';
import 'package:lightweight_notes/platform/storage_io.dart';

const _app = 'com.donglan.dongrannote';
const _source = NativeInboundBatchSource(
  batchId: 'incoming',
  instanceId: 'center',
  groupId: 'group',
  deviceId: 'a',
  applicationId: _app,
  installationId: 'install-a',
  replicaId: 'phone',
  certificateSha256: 'fixture',
);

NoteSyncSourceVersions _versions() => NoteSyncSourceVersions(
  instanceId: 'center',
  groupId: 'group',
  spaceId: 'library',
);

NativeDispatchTarget _target(String device, {String? install}) =>
    NativeDispatchTarget(
      deviceId: device,
      applicationId: _app,
      installationId: install ?? 'install-$device',
      spaceId: 'library',
    );

NoteSyncCommitKey _key(String epoch) => NoteSyncCommitKey(
  applicationId: _app,
  spaceId: 'library',
  replicaId: 'desktop',
  businessEpoch: epoch,
  sourceReplicaId: 'phone',
  batchId: 'incoming',
  contentDigest: Uint8List(32),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a retained conflict only proves the received version for its original installation', () {
    final versions = _versions();
    final receipt = NoteSyncCommitReceipt(
      key: _key('current'),
      receipt: encodeJson({
        'format': 'dongrannote.library-applied',
        'sourceDeviceId': 'a',
        'transactions': [
          {
            'outcome': 'retainedConflict',
            'objects': [
              {'remoteContentId': 'theirs', 'selectedContentId': 'ours'},
            ],
          },
        ],
      }),
    );
    versions.remember(_source, receipt);
    expect(versions.forTarget(_target('a')), ['theirs']);
    expect(versions.forTarget(_target('a', install: 'replacement')), isEmpty);
    expect(versions.forTarget(_target('b')), isEmpty);
    final otherGroup = NoteSyncSourceVersions(
      instanceId: 'center',
      groupId: 'another',
      spaceId: 'library',
    )..remember(_source, receipt);
    expect(otherGroup.forTarget(_target('a')), isEmpty);
    versions.useEpoch('restored');
    versions.remember(_source, receipt);
    expect(versions.forTarget(_target('a')), isEmpty);
  });

  test('a broken history entry does not suppress or block a send', () async {
    final versions = _versions();
    final key = _key('current');
    for (final bytes in [
      Uint8List.fromList([0xff]),
      encodeJson({
        'format': 'dongrannote.library-applied',
        'sourceDeviceId': 'a',
        'transactions': [
          {
            'objects': [
              {'remoteContentId': 'partial'},
              {'remoteContentId': null},
            ],
          },
        ],
      }),
    ]) {
      versions.remember(
        _source,
        NoteSyncCommitReceipt(key: key, receipt: bytes),
      );
    }
    expect(versions.forTarget(_target('a')), isEmpty);

    final store = MemoryKeyValueStore();
    final repo = await LibraryRepository.open(store: store);
    addTearDown(repo.close);
    final address = await contentDigest(encodeJson(key.lookupAddress));
    store.records['sync/applied-v1/$address'] = encodeJson({'version': 1});
    expect(
      await repo.readSyncSourceReceipts(
        applicationId: key.applicationId,
        spaceId: key.spaceId,
        replicaId: key.replicaId,
        epoch: key.businessEpoch,
        batches: [(key.sourceReplicaId, key.batchId)],
      ),
      isEmpty,
    );
  });

  test('first publication after restart keeps B pending and does not echo the phone revision to A', () async {
    final parent = await Directory('build/tool-temp').absolute
        .create(recursive: true);
    final root = await parent.createTemp('source-versions-');
    final sdk = loadNoteSyncSdk(
      packagedLibraryPath: File(
        'third_party/globalsend_sdk/windows/globalsend_sdk.dll',
      ).absolute.path,
    );
    final custody = await Directory('${root.path}/custody').create();
    NativeBatchStore openStore() => sdk.openBatchStore(
      NativeBatchOptions(
        databasePath: '${root.path}/journal.sqlite',
        privateAttachmentRoot: custody.path,
        applicationId: _app,
        spaceId: 'library',
        replicaId: 'desktop',
        maxRecordBytes: 1048576,
        maxAttachmentBytes: 1048576,
      ),
    );
    Future<LibraryRepository> openRepo() async => LibraryRepository.openCatalog(
      store: await PageBlockStore.open(
        await FileKeyValueStore.open(Directory('${root.path}/business')),
      ),
    );
    NoteSyncBusiness business(LibraryRepository repo, String replica) =>
        NoteSyncBusiness(
          repository: repo,
          sdk: sdk,
          replicaId: replica,
          applicationId: _app,
          spaceId: 'library',
        );
    final source = await LibraryRepository.open(store: MemoryKeyValueStore());
    var repo = await openRepo();
    var store = openStore();
    var owner = business(repo, 'desktop');
    var port = NoteSyncBusinessPort(owner);
    var client = await NoteSyncBusinessClient.connect(port.sendPort);
    var versions = _versions();
    final plan = NativeDispatchPlan(
      instanceId: 'center',
      groupId: 'group',
      targets: [_target('a'), _target('b')],
    );
    Future<NoteSyncSubmission> publish() =>
        owner.withPreparedLibrary((prepared) async {
          versions.useEpoch(prepared.businessEpoch);
          return NoteSyncOutbox(
            sdk: sdk,
            store: store,
            stagingDirectory: Directory('${root.path}/staging'),
            receivedFrom: versions.forTarget,
          ).submit(prepared, plan);
        });
    Notebook note(String title) => Notebook(
      id: 'same-note',
      title: title,
      pages: [NotePage(id: 'page')],
    );
    try {
      await source.saveNotebook(note('from phone'));
      final data = await business(
        source,
        'phone',
      ).withPreparedLibrary((prepared) async => prepared.message().encode());
      final key = _key(await owner.currentEpoch());
      await client.apply(
        NoteSyncIncomingBatch(
          key: key,
          sourceDeviceId: 'a',
          payload: data,
          attachments: const {},
        ),
      );
      versions.remember(_source, (await client.lookup(key))!);
      final first = await publish();
      expect(store.dispatchPlan(first.batchId!)!.targets.single.deviceId, 'b');
      final before = store.metadataSequence;
      await client.close();
      await port.close();
      store.close();
      await repo.close();

      repo = await openRepo();
      store = openStore();
      owner = business(repo, 'desktop');
      port = NoteSyncBusinessPort(owner);
      client = await NoteSyncBusinessClient.connect(port.sendPort);
      versions = _versions();
      await versions.restore(client, const [
        [_source],
      ], throughSequence: before);
      final addresses = versions.senders(
        before,
        (_) => fail('re-read restored journal'),
      );
      expect(addresses, [('a', _app, 'install-a')]);
      final reads = <int>[];
      Iterable<List<NativeInboundBatchSource>> tail(int after) sync* {
        reads.add(after);
        yield const [_source];
        if (reads.length == 1) throw StateError('interrupted page');
      }

      expect(() => versions.senders(before + 1, tail), throwsStateError);
      expect(versions.senders(before + 1, tail), [('a', _app, 'install-a')]);
      versions.senders(before + 1, tail);
      expect(reads, [before, before]);
      expect((await publish()).batchId, first.batchId);
      expect(store.metadataSequence, before);
      expect(store.progress(first.batchId!, 'b')!.cancelled, isFalse);
      expect(versions.forTarget(_target('a')), isNotEmpty);
      expect(
        await client.sourceReceipts('after-restore', [('phone', 'incoming')]),
        isEmpty,
      );
      await repo.saveNotebook(note('edited on desktop'));
      final next = await publish();
      expect(
        store.dispatchPlan(next.batchId!)!.targets.map((t) => t.deviceId),
        ['a', 'b'],
      );
    } finally {
      await client.close();
      await port.close();
      store.close();
      await repo.close();
      await source.close();
      await root.delete(recursive: true);
    }
  }, skip: !Platform.isWindows);
}
