import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/key_value_store.dart';
import 'package:lightweight_notes/data/note_sync_profile.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/platform/note_sync_profile_store.dart';
import 'package:lightweight_notes/platform/storage_io.dart';

NoteSyncProfile _profile({String issuer = 'public-issuer'}) => NoteSyncProfile(
  origin: 'https://sync.example.test/',
  prefix: '/sdk',
  instanceId: 'center-a',
  issuerPublicKeyPem: issuer,
  installationId: 'note-installation-a',
);

void main() {
  test(
    'provider-local binding persists without becoming business records',
    () async {
      final parent = await Directory('build').create(recursive: true);
      final root = await parent.createTemp('note-sync-profile-');
      addTearDown(() => root.delete(recursive: true));
      final store = await PageBlockStore.open(
        await FileKeyValueStore.open(root),
      );
      addTearDown(store.close);
      final before = await store.keys();
      final local = NoteSyncProfileStore.forProvider(store);
      expect(await local.read(), isNull);
      expect(await local.directory.exists(), isFalse);
      await Future.wait([local.create(_profile()), local.create(_profile())]);
      expect((await local.read())!.matches(_profile()), isTrue);
      expect(await store.keys(), before);
      await expectLater(
        local.create(_profile(issuer: 'changed')),
        throwsStateError,
      );
      expect((await local.read())!.issuerPublicKeyPem, 'public-issuer');
      expect(
        NoteSyncProfileStore.forProvider(store).directory.path,
        '${await root.resolveSymbolicLinks()}/sync-sdk-v1/com.donglan.dongrannote',
      );
    },
  );

  test(
    'key preparation is monotonic and cannot change the installation pin',
    () async {
      final parent = await Directory('build').create(recursive: true);
      final root = await parent.createTemp('note-sync-key-intent-');
      addTearDown(() => root.delete(recursive: true));
      final local = NoteSyncProfileStore.atSdkRoot(root.path);
      await expectLater(local.markKeyPrepared(_profile()), throwsStateError);
      await local.create(_profile());
      expect((await local.read())!.keyPrepared, isFalse);
      await Future.wait([
        local.markKeyPrepared(_profile()),
        local.create(_profile()),
      ]);
      expect((await local.read())!.keyPrepared, isTrue);
      await local.create(_profile());
      expect((await local.read())!.keyPrepared, isTrue);
      await expectLater(
        local.markKeyPrepared(_profile(issuer: 'other')),
        throwsStateError,
      );
      expect((await local.read())!.issuerPublicKeyPem, 'public-issuer');
    },
  );

  test('native private root is required; memory remains usable without it', () {
    expect(
      () => NoteSyncProfileStore.forProvider(MemoryKeyValueStore()),
      throwsUnsupportedError,
    );
  });

  test('center address and stored app/space are explicit', () {
    final profile = _profile();
    expect(profile.origin, 'https://sync.example.test');
    expect(NoteSyncProfile.fromJson(profile.toJson()).matches(profile), isTrue);
    for (final origin in [
      'http://sync.example.test',
      'https://user:secret@sync.example.test',
      'https://sync.example.test/sdk',
      'https://sync.example.test?token=x',
    ]) {
      expect(
        () => NoteSyncProfile(
          origin: origin,
          prefix: '',
          instanceId: 'a',
          issuerPublicKeyPem: 'issuer',
          installationId: 'i',
        ),
        throwsFormatException,
      );
    }
    expect(
      () =>
          NoteSyncProfile.fromJson({...profile.toJson(), 'spaceId': 'note-a'}),
      throwsFormatException,
    );
  });
}
