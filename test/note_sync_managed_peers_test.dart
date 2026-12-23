import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:lightweight_notes/platform/note_sync_managed_peers.dart';

void main() {
  test(
    'exact routes and local removal/alias survive reopen and restore',
    () async {
      final dir = await Directory('build/tool-temp')
          .createTemp('managed-peers-');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/managed-peers.json');
      final peer = <String, dynamic>{
        'deviceId': 'd',
        'applicationId': 'a',
        'installationId': 'i',
        'spaceId': 's',
        'name': 'phone',
        'platform': 'Android',
      };
      final peers = NoteManagedPeers(file);
      await peers.load();
      await peers.update(peer, removed: true, alias: '我的手机');
      expect(peers.removed(peer), isTrue);
      for (final field in NoteManagedPeers.fields) {
        expect(peers.removed({...peer, field: 'other'}), isFalse);
      }
      final reopened = NoteManagedPeers(file);
      await reopened.load();
      expect(reopened.removed(peer), isTrue);
      expect(reopened.rows.single['alias'], '我的手机');
      await reopened.update(peer, removed: false);
      expect(reopened.removed(peer), isFalse);
      expect(reopened.rows.single['alias'], '我的手机');
      await reopened.update(peer, alias: '');
      expect(reopened.rows.single['alias'], '');
      expect(await File('${dir.path}/targets.json').exists(), isFalse);
    },
  );
  test('invalid identity cannot be persisted', () async {
    final peers = NoteManagedPeers(
      File('build/tool-temp/not-written-peers.json'),
    );
    await expectLater(
      peers.update({'deviceId': 'd'}, removed: true),
      throwsArgumentError,
    );
    expect(peers.rows, isEmpty);
  });
}
