import 'dart:convert';

import 'package:lightweight_notes/core/models.dart' show newId;
import 'package:lightweight_notes/platform/note_sync_runtime_identity.dart';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/data/note_sync_profile.dart';
import 'package:lightweight_notes/platform/storage_io.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';
import 'package:lightweight_notes/platform/note_sync_controller_io.dart';
import 'package:lightweight_notes/platform/note_sync_profile_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('busy center can be retried in place with the original installation', () async {
    final root = await Directory('build/tool-temp').createTemp('retry-');
    final repo = await LibraryRepository.openCatalog(
      store: await PageBlockStore.open(await FileKeyValueStore.open(root)),
    );
    final profiles = NoteSyncProfileStore.forProvider(repo.store);
    final dll = File('third_party/globalsend_sdk/windows/globalsend_sdk.dll').absolute.path;
    final sdk = GlobalSendNative.open(dll);
    final now = DateTime.now().millisecondsSinceEpoch;
    final issuer = sdk.createKeyStoreIdentity(
      applicationId: 'com.donglan.dongrannote.sync_fixture',
      installationId: newId('test-issuer'),
      notBeforeMs: now-60000, notAfterMs: now+86400000,
    );
    final ca = utf8.encode(issuer.certificatePem);
    final profile = NoteSyncProfile(origin:'https://127.0.0.1:1',prefix:'',
      instanceId:'isolated-test',issuerPublicKeyPem:issuer.publicKeyPem,
      installationId:newId('test-installation'));
    final controller = WindowsNoteSyncController.forIsolatedTest(repo,dllPath:dll,centerCaPem:ca);
    NoteSyncRuntimeIdentity? owner;
    var created = false;
    try {
      await profiles.create(profile);
      owner = await NoteSyncRuntimeIdentity.open(core:sdk,profile:profile,root:profiles.directory.path,create:true,testCa:ca);
      created = true;
      await profiles.markKeyPrepared(profile);
      await expectLater(controller.initialize(), throwsStateError);
      expect(controller.initializationFailed, isTrue);
      expect(controller.failure, contains('另一个窗口'));
      owner.closeCenter();
      owner = null;
      await Future.wait([controller.initialize(),controller.initialize()]);
      expect(controller.failure, isNull);
      expect(controller.initializationFailed,isFalse);
      expect(controller.registered,isFalse);
      expect((await profiles.read())!.matches(profile),isTrue);
    } finally {
      owner?.closeCenter();
      await controller.close();
      await repo.close();
      if (created) {
        final key = sdk.openKeyStoreIdentity(applicationId:NoteSyncProfile.applicationId,installationId:profile.installationId);
        try {key.delete();} finally {key.close();}
      }
      try {issuer.delete();} finally {issuer.close();}
      await root.delete(recursive:true);
    }
  },skip:!Platform.isWindows);
  test('identity recovery retries the original and retires only on reset',
      () async {
    final root = await Directory('build/tool-temp').createTemp('sync-reset-');
    final repo = await LibraryRepository.openCatalog(
      store: await PageBlockStore.open(await FileKeyValueStore.open(root)),
    );
    final profiles = NoteSyncProfileStore.forProvider(repo.store);
    final controller = WindowsNoteSyncController.forIsolatedTest(
      repo,
      dllPath: File('third_party/globalsend_sdk/windows/globalsend_sdk.dll')
          .absolute.path,
      centerCaPem: Uint8List(0),
    );
    try {
      final note = await repo.createNotebook('离线笔记');
      final missing = NoteSyncProfile(
        origin: 'https://127.0.0.1:1',
        prefix: '',
        instanceId: 'isolated-test',
        issuerPublicKeyPem: 'never-contacted',
        installationId: newId('missing-test-key'),
      );
      await profiles.create(missing);
      await profiles.markKeyPrepared(missing);
      for (var attempt = 0; attempt < 2; attempt++) {
        await expectLater(controller.initialize(), throwsStateError);
        expect(controller.failure, contains('未找到本机原有的同步密钥'));
        expect(controller.canExitSync, isTrue);
        expect(NoteSyncProfileStore.forProvider(repo.store).directory.path,
            profiles.directory.path);
      }
      await controller.exitSync();
      expect(controller.initializationFailed, isFalse);
      expect(controller.registered, isFalse);
      expect(await NoteSyncProfileStore.forProvider(repo.store).read(), isNull);
      expect((await profiles.read())!.matches(missing), isTrue);
      expect(repo.notebooks.single.id, note.id);
    } finally {
      await controller.close();
      await repo.close();
      await root.delete(recursive: true);
    }
  }, skip: !Platform.isWindows);

  final fixture = Platform.environment['NOTE_LOGIN_FIXTURE'];
  test(
    'PKCE cancel, expiry, approval, original installation and restored session',
    () async {
      final config = jsonDecode(fixture!) as Map;
      final dir = Directory(config['dir'] as String);
      final base = await Directory('build/tool-temp').resolveSymbolicLinks();
      expect(
        await dir.resolveSymbolicLinks(),
        startsWith('$base${Platform.pathSeparator}note-login-'),
      );
      final data = await Directory('${dir.path}/data').create();
      final repo = await LibraryRepository.openCatalog(
        store: await PageBlockStore.open(await FileKeyValueStore.open(data)),
      );
      final profiles = NoteSyncProfileStore.forProvider(repo.store);
      expect(await profiles.read(), isNull);
      final dll = File('third_party/globalsend_sdk/windows/globalsend_sdk.dll')
          .absolute
          .path;
      final origin = config['origin'] as String;
      WindowsNoteSyncController create() =>
          WindowsNoteSyncController.forIsolatedTest(
            repo,
            dllPath: dll,
            centerCaPem: Uint8List.fromList(
              utf8.encode(config['caPem'] as String),
            ),
            loginTestOrigin: origin,
          );
      var controller = create();
      try {
        await controller.initialize();
        final first = (await controller.beginLogin())!;
        expect(first.qrPayload, 'globalsend:pair:${first.id}');
        expect(
          first.browserUrl.toString(),
          '$origin/gs/app/#authorize=${first.id}',
        );
        expect(await controller.pollLogin(first.id), isFalse);
        await controller.cancelLogin(first.id);
        final second = (await controller.beginLogin())!;
        expect(second.id, isNot(first.id));
        await expectLater(
          controller.pollLogin(second.id),
          throwsA(predicate((e) => e.toString().contains('过期'))),
        );
        final last = (await controller.beginLogin())!;
        expect(await controller.pollLogin(last.id), isTrue);
        final original = (await profiles.read())!;
        await controller.close();
        controller = create();
        await controller.initialize();
        expect(controller.registered, isTrue);
        expect(await controller.beginLogin(), isNull);
        expect(
          (await profiles.read())!.installationId,
          original.installationId,
        );
      } finally {
        await controller.close();
        final profile = await profiles.read();
        await repo.close();
        if (profile != null && profile.keyPrepared) {
          final key = loadNoteSyncSdk(packagedLibraryPath: dll)
              .openKeyStoreIdentity(
                applicationId: NoteSyncProfile.applicationId,
                installationId: profile.installationId,
              );
          try {
            key.delete();
          } finally {
            key.close();
          }
        }
      }
    },
    skip: fixture == null || !Platform.isWindows,
  );
}
