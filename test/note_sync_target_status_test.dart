import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/platform/note_sync_controller.dart';

Map<String, Object?> target(
  String device,
  String installation,
  String? stage, {
  bool cancelled = false,
  String space = 'library',
}) => {
  'deviceId': device,
  'applicationId': 'note',
  'installationId': installation,
  'spaceId': space,
  'stage': stage,
  'cancelled': cancelled,
};

void main() {
  test('pending stages are per original target, not per unfinished batch', () {
    final pending = noteSyncPendingTargets([
      {
        'targets': [
          target('a', 'one', 'applied'),
          target('b', 'two', 'queued'),
        ],
      },
      {
        'targets': [target('b', 'two', 'received')],
      },
    ], knownDevices: const []);
    expect(pending, hasLength(1));
    expect(pending.single.target.deviceId, 'b');
    expect(pending.single.queuedCount, 1);
    expect(pending.single.receivedCount, 1);
    expect(pending.single.unknownCount, 0);
  });

  test(
    'confirmation only names queued batches on this exact route and store',
    () {
      final session = Object();
      final pending = noteSyncPendingTargets(
        [
          for (final (index, stage) in [
            'queued',
            'received',
            'applied',
            null,
            'queued',
          ].indexed)
            {
              'batchId': 'batch-$index',
              'targets': [
                target('phone', 'one', stage, cancelled: stage == 'applied'),
              ],
            },
          {
            'batchId': 'other',
            'targets': [
              target('phone', 'two', 'queued'),
              target('other', 'three', 'queued', cancelled: true),
            ],
          },
        ],
        knownDevices: const [],
        session: session,
      );
      expect(pending, hasLength(2));
      expect(pending.first.session, same(session));
      expect(pending.first.queuedBatchIds, ['batch-0', 'batch-4']);
      expect(pending.first.receivedCount, 1);
      expect(pending.first.unknownCount, 1);
      expect(pending.last.queuedBatchIds, ['other']);
      expect(
        () => pending.first.queuedBatchIds.add('next'),
        throwsUnsupportedError,
      );
    },
  );

  test('cancelled targets do not reappear as waiting work', () {
    expect(
      noteSyncPendingTargets([
        {
          'targets': [target('a', 'one', 'queued', cancelled: true)],
        },
      ], knownDevices: const []),
      isEmpty,
    );
  });

  test('installation and space remain distinct on the same device', () {
    const label = NoteSyncDevice(
      deviceId: 'a',
      name: '已选安装',
      platform: 'Windows',
      applicationId: 'note',
      installationId: 'one',
    );
    final pending = noteSyncPendingTargets(
      [
        {
          'targets': [target('a', 'one', 'queued')],
        },
        {
          'targets': [target('a', 'two', 'received')],
        },
        {
          'targets': [target('a', 'one', 'queued', space: 'original-space')],
        },
      ],
      knownDevices: const [label],
    );
    expect(pending, hasLength(3));
    expect(pending.first.target.name, '已选安装');
    expect(pending[1].target.installationId, 'two');
    expect(pending[1].target.name, 'a');
    expect(pending.last.target.spaceId, 'original-space');
    expect(pending.last.target.name, 'a');
  });

  test(
    'original target remains visible without current selection or roster',
    () {
      final pending = noteSyncPendingTargets([
        {
          'targets': [target('old-device', 'old-install', null)],
        },
      ], knownDevices: const []);
      expect(pending.single.target.deviceId, 'old-device');
      expect(pending.single.target.installationId, 'old-install');
      expect(pending.single.unknownCount, 1);
      expect(pending.single.queuedCount, 0);
    },
  );
}
