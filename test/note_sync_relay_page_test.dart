import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';
import 'package:lightweight_notes/platform/note_sync_relay_page.dart';

NativeBatchApplicationKey _key({
  String epoch = '',
  String source = 'phone',
  String space = 'library',
}) => NativeBatchApplicationKey(
  applicationId: 'note',
  spaceId: space,
  replicaId: 'tablet',
  businessEpoch: epoch,
  sourceReplicaId: source,
  batchId: 'one',
  contentDigest: Uint8List(32),
);

const NativeRelayFilePoll _page = (
  attempted: true,
  transferStatus: 13,
  peerStatus: 0,
  retryAfterMs: 250,
  nextAfter: 'next',
);

void main() {
  test('a receive and repeated lookups enqueue one apply per source', () {
    final result = readNoteRelayPage(
      epoch: 'current',
      proofs: const {},
      poll: (receive, lookup) {
        expect(lookup(_key()), isNull);
        receive('phone', 'one');
        expect(lookup(_key()), isNull);
        expect(lookup(_key(source: 'laptop')), isNull);
        return _page;
      },
    );
    expect(result['received'], [
      {'sourceReplicaId': 'phone', 'batchId': 'one'},
      {'sourceReplicaId': 'laptop', 'batchId': 'one'},
    ]);
    expect(result['used'], isEmpty);
    expect(result['transferStatus'], 13);
    expect(result['nextAfter'], 'next');
    expect(result['retryAfterMs'], 250);
  });

  test('a receipt lookup reuses the original committed proof', () {
    final proof = NativeBatchBusinessReceipt(
      key: _key(epoch: 'current'),
      receipt: Uint8List.fromList([1, 2]),
    );
    final result = readNoteRelayPage(
      epoch: 'current',
      proofs: {('phone', 'one'): proof},
      poll: (receive, lookup) {
        expect(lookup(_key()), same(proof));
        expect(lookup(_key()), same(proof));
        return _page;
      },
    );
    expect(result['received'], isEmpty);
    expect(result['used'], [
      {'sourceReplicaId': 'phone', 'batchId': 'one'},
    ]);
  });

  test('never acknowledges a batch from another epoch or space', () {
    for (final key in [
      _key(epoch: 'before-restore'),
      _key(epoch: 'current', space: 'other'),
    ]) {
      expect(
        () => readNoteRelayPage(
          epoch: 'current',
          proofs: {
            ('phone', 'one'): NativeBatchBusinessReceipt(
              key: key,
              receipt: Uint8List(1),
            ),
          },
          poll: (receive, lookup) {
            lookup(_key());
            return _page;
          },
        ),
        throwsA(
          isA<GlobalSendNativeException>().having(
            (error) => error.callStatus,
            'status',
            NativeCallStatus.recoveryRequired,
          ),
        ),
      );
    }
  });
}
