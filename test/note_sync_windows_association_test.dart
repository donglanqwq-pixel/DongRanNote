import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/note_sync_profile.dart';
import 'package:lightweight_notes/platform/note_sync_windows_association.dart';

void main() {
  const key = 'public installation key\n';
  final profile = NoteSyncProfile(
    origin: 'https://sync.example.test',
    prefix: '/gs',
    instanceId: 'original-instance',
    issuerPublicKeyPem: 'original-issuer',
    installationId: 'original-install',
  );
  const center = NoteSyncAssociationCenter('https://sync.example.test', '/gs');
  Map<String, dynamic> approval() => {
    'protocolVersion': 1,
    'operation': 1,
    'applicationId': NoteSyncProfile.applicationId,
    'installationId': profile.installationId,
    'publicKeySha256': sha256.convert(utf8.encode(key)).toString(),
    'state': 'approved',
    'centerUrl': 'https://sync.example.test/gs',
    'joinCredential': 'sensitive-test-code',
    'expiresAtMs': 101,
  };
  String? validate(Map<String, dynamic> response) => noteSyncApprovedCredential(
    response,
    discovered: center,
    profile: profile,
    publicKeyPem: key,
    nowMillis: 100,
  );

  test('discovery obtains HTTPS origin/prefix without user inputs', () {
    final found = noteSyncDiscoveredCenter({
      'protocolVersion': 1,
      'operation': 0,
      'applicationId': NoteSyncProfile.applicationId,
      'installationId': '',
      'publicKeySha256': '',
      'state': 'ready',
      'centerUrl': 'https://sync.example.test/gs/',
    });
    expect(found.matches(center), true);
  });
  test(
    'approval is bound to original operation application installation and key',
    () {
      expect(validate(approval()), 'sensitive-test-code');
      for (final change in [
        {'operation': 0},
        {'applicationId': 'another-app'},
        {'installationId': 'another-install'},
        {'publicKeySha256': 'another-key'},
        {'protocolVersion': 2},
        {'expiresAtMs': 100},
        {'joinCredential': ''},
      ]) {
        expect(
          () => validate({...approval(), ...change}),
          throwsFormatException,
        );
      }
    },
  );
  test(
    'decline is distinct from unavailable and never supplies a credential',
    () {
      expect(validate({...approval(), 'state': 'declined'}), isNull);
      for (final state in ['unavailable', 'failed', 'ready', 'unknown']) {
        expect(
          () => validate({...approval(), 'state': state}),
          throwsA(anyOf(isStateError, isFormatException)),
        );
      }
    },
  );
  test('center change and unsafe URLs are rejected without exposing code', () {
    for (final url in [
      'https://other.example.test/gs',
      'https://sync.example.test/another',
      'http://sync.example.test/gs',
      'https://user:pw@sync.example.test/gs',
      'https://sync.example.test/gs?secret=sensitive-test-code',
      'https://sync.example.test/gs#sensitive-test-code',
    ]) {
      try {
        validate({...approval(), 'centerUrl': url});
        fail('Unsafe center was accepted');
      } catch (error) {
        expect(error, isNot(isA<TestFailure>()));
        expect('$error', isNot(contains('sensitive-test-code')));
      }
    }
  });
}
