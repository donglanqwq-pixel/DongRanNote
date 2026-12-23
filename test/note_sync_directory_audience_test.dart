import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';
import 'package:lightweight_notes/platform/note_sync_directory_audience.dart';

const app = 'com.donglan.dongrannote';
NativeBatchWriteGrant grant(
  String device,
  String install, {
  String application = app,
  int expiry = 0,
  bool revoked = false,
}) => (
  sender: NativeLinkEndpoint(
    deviceId: device,
    applicationId: application,
    installationId: install,
  ),
  state: (
    version: (generation: 1, revision: 1),
    expiresAtMs: expiry,
    revoked: revoked,
  ),
);

void main() {
  test(
    'receive-only B remains visible to authorized A, then revocation removes A',
    () {
      var localGrants = [grant('A-device', 'A-install')];
      var reads = 0;
      Set<String> audience() => noteSyncDirectoryAudience(
        outgoingDevices: const [], // B never selects A as an outgoing target.
        inboundSources: readNoteSyncDirectorySources(
          readPage: (_) {
            reads++;
            return (grants: localGrants, nextAfter: null);
          },
          applicationId: app,
          installationId: 'B-install',
          nowMs: 100,
          denied: (_) => false,
        ),
      );
      expect(audience(), {'A-device'});
      expect(audience(), {
        'A-device',
      }); // Restore/renewal rereads original grants.
      localGrants = [grant('A-device', 'A-install', revoked: true)];
      expect(audience(), isEmpty);
      expect(reads, 3);
    },
  );

  test(
    'exact inbound scope, expiry, peer revocation and pagination are respected',
    () {
      final rows = [
        grant('valid', 'one'),
        grant('valid', 'two'),
        grant('foreign-app', 'other', application: 'other.app'),
        grant('self', 'local'),
        grant('expired', 'expired', expiry: 100),
        grant('revoked', 'revoked', revoked: true),
        grant('denied', 'denied'),
        grant('future', 'future', expiry: 101),
      ];
      final sources = readNoteSyncDirectorySources(
        readPage: (after) => after == null
            ? (grants: rows.take(4).toList(), nextAfter: rows[3].sender)
            : (grants: rows.skip(4).toList(), nextAfter: null),
        applicationId: app,
        installationId: 'local',
        nowMs: 100,
        denied: (sender) => sender.installationId == 'denied',
      );
      expect(sources.map((row) => row.sender.installationId), [
        'one',
        'two',
        'future',
      ]);
      expect(
        noteSyncDirectoryAudience(
          outgoingDevices: ['chosen', 'valid'],
          inboundSources: sources,
        ),
        {'chosen', 'valid', 'future'},
      );
    },
  );
}
