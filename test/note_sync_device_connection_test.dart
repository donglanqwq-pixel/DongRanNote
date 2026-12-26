import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';
import 'package:lightweight_notes/platform/note_sync_controller.dart';
import 'package:lightweight_notes/platform/note_sync_receiver_execution.dart';
import 'package:lightweight_notes/platform/note_sync_windows_receiver.dart';
import 'package:lightweight_notes/ui/note_sync_status.dart';

import 'note_sync_dialog_test.dart' show FakeSyncController;

const target = NoteSyncDevice(
  deviceId: 'phone',
  name: '手机',
  platform: 'android',
  applicationId: 'note',
  installationId: 'one',
);
const other = NoteSyncDevice(
  deviceId: 'phone',
  name: '手机',
  platform: 'android',
  applicationId: 'note',
  installationId: 'two',
);
const peer = NativeLinkEndpoint(
  deviceId: 'phone',
  applicationId: 'note',
  installationId: 'one',
);

class _ConnectionController extends FakeSyncController {
  DateTime? observed;
  @override
  DateTime? lastDirectConnectionFor(NoteSyncDevice device) =>
      device.route == target.route ? observed : null;
}

NativeInboundBatchSource source({
  String installation = 'one',
  NativeInboundTransport transport = NativeInboundTransport.direct,
}) => NativeInboundBatchSource(
  batchId: 'batch',
  instanceId: 'center',
  groupId: 'group',
  deviceId: 'phone',
  applicationId: 'note',
  installationId: installation,
  replicaId: 'source',
  certificateSha256: 'fixture',
  transport: transport,
);

NoteSyncInboundResult result() => NoteSyncInboundResult(
  'source',
  'batch',
  NativeBatchBusinessReceipt(
    key: NativeBatchApplicationKey(
      applicationId: 'note',
      spaceId: 'library',
      replicaId: 'local',
      businessEpoch: 'epoch',
      sourceReplicaId: 'source',
      batchId: 'batch',
      contentDigest: Uint8List(32),
    ),
    receipt: Uint8List.fromList([1]),
  ),
  null,
);

void main() {
  test('roster and grants cannot create route evidence', () {
    final controller = _ConnectionController()
      ..registered = true
      ..devices = [target]
      ..targets = [target]
      ..writableInstallations = {'one'};
    expect(noteSyncDeviceConnectionStatus(controller, target), isNull);
  });

  test('relay wait belongs to the exact installation, and needs its token', () {
    final controller = _ConnectionController()
      ..relayDestination = (target: target, sequence: 1);
    expect(noteSyncDeviceConnectionStatus(controller, target), isNull);
    controller.waitingSyncRelay = (session: Object(), token: 1);
    expect(noteSyncDeviceConnectionStatus(controller, target), '等待直连');
    expect(noteSyncDeviceConnectionStatus(controller, other), isNull);
  });

  test('direct evidence expires and cannot travel to another installation', () {
    final now = DateTime(2026, 12, 25, 10);
    final controller = _ConnectionController()..observed = now;
    expect(
      noteSyncDeviceConnectionStatus(controller, target, now: now),
      '刚刚直连',
    );
    expect(noteSyncDeviceConnectionStatus(controller, other, now: now), isNull);
    expect(
      noteSyncDeviceConnectionStatus(
        controller,
        target,
        now: now.add(noteSyncDirectEvidenceLifetime),
      ),
      isNull,
    );
    expect(
      noteSyncDeviceConnectionStatus(
        controller,
        target,
        now: now.subtract(const Duration(seconds: 1)),
      ),
      isNull,
    );
  });

  test(
    'only one verified peer with matching applied direct source qualifies',
    () {
      NativeLinkEndpoint? confirmed({
        List<NativeLinkEndpoint> peers = const [peer],
        List<NoteSyncInboundResult>? results,
        NativeInboundBatchSource? origin,
      }) => noteSyncConfirmedDirectPeer(
        peers: peers,
        results: results ?? [result()],
        sourceFor: (_, _) => origin,
      );
      expect(confirmed(origin: source()), same(peer));
      expect(confirmed(peers: [], origin: source()), isNull);
      expect(
        confirmed(
          peers: [
            peer,
            const NativeLinkEndpoint(
              deviceId: 'phone',
              applicationId: 'note',
              installationId: 'two',
            ),
          ],
          origin: source(),
        ),
        isNull,
      );
      expect(confirmed(origin: source(installation: 'two')), isNull);
      expect(
        confirmed(origin: source(transport: NativeInboundTransport.relay)),
        isNull,
      );
      expect(
        confirmed(origin: source(transport: NativeInboundTransport.unknown)),
        isNull,
      );
      expect(confirmed(), isNull);
      expect(confirmed(results: [], origin: source()), isNull);
      expect(
        confirmed(
          results: [const NoteSyncInboundResult('source', 'batch', null, null)],
          origin: source(),
        ),
        isNull,
      );
    },
  );
}
