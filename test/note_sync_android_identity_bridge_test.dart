import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/note_sync_profile.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';
import 'package:lightweight_notes/platform/note_sync_android_identity_bridge.dart';
import 'package:lightweight_notes/platform/note_sync_runtime_identity.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('lightweight_notes/sync_identity');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('exact installation absence is explicit rather than a signing error fallback', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'hasIdentity');
      expect(call.arguments, {'installationId': 'original'});
      return {'exists': false};
    });
    expect(
      await NoteSyncAndroidIdentityBridge().identityExists('original'),
      isFalse,
    );
    messenger.setMockMethodCallHandler(channel, (_) async {
      throw PlatformException(code: 'security');
    });
    await expectLater(
      NoteSyncAndroidIdentityBridge().identityExists('original'),
      throwsA(isA<PlatformException>()),
    );
  });

  test(
    'prepared installation never creates a replacement for a missing key',
    () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'hasIdentity');
        return {'exists': false};
      });
      NoteSyncProfile profile(bool prepared) => NoteSyncProfile(
        origin: 'https://center.test',
        prefix: '/gs',
        instanceId: 'center',
        issuerPublicKeyPem: 'PUBLIC',
        installationId: 'original',
        keyPrepared: prepared,
      );
      final bridge = NoteSyncAndroidIdentityBridge();
      expect(
        await NoteSyncRuntimeIdentity.androidKeyMissing(
          profile: profile(false),
          android: bridge,
        ),
        isTrue,
      );
      await expectLater(
        NoteSyncRuntimeIdentity.androidKeyMissing(
          profile: profile(true),
          android: bridge,
        ),
        throwsStateError,
      );
    },
  );

  test('system trust pins and public identity use owned typed bytes', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return switch (call.method) {
        'fetchTrust' => {
          'instanceId': 'center',
          'issuerPublicKeyPem': Uint8List.fromList([65, 66]),
        },
        'openIdentity' => {
          'certificatePem': Uint8List.fromList([67]),
          'publicKeyPem': Uint8List.fromList([68]),
        },
        _ => null,
      };
    });
    final bridge = NoteSyncAndroidIdentityBridge();
    final trust = await bridge.fetchTrust(
      origin: 'https://center.test',
      prefix: '/gs',
    );
    expect(trust.instanceId, 'center');
    expect(trust.issuerPublicKeyPem, [65, 66]);
    final identity = await bridge.openIdentity(
      installationId: 'original',
      create: false,
    );
    expect(identity.certificatePem, [67]);
    expect(identity.publicKeyPem, [68]);
    expect(calls[1].arguments, {'installationId': 'original', 'create': false});
    await bridge.close();
  });

  test('failed native claim releases the original 64-bit ticket', () async {
    const ticket = 9007199254740993;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'prepareCenter'
          ? {'ticket': ticket, 'engineOwnerScope': 9007199254740995}
          : null;
    });
    final bridge = NoteSyncAndroidIdentityBridge();
    final core = loadNoteSyncSdk(
      packagedLibraryPath: File(
        'third_party/globalsend_sdk/windows/globalsend_sdk.dll',
      ).absolute.path,
    );
    await expectLater(
      bridge.claimCenter(
        core: core,
        profile: NoteSyncProfile(
          origin: 'https://center.test',
          prefix: '/gs',
          instanceId: 'center',
          issuerPublicKeyPem: 'PUBLIC',
          installationId: 'original',
        ),
        statePath: 'provider/sync-sdk-v1/identity-state',
      ),
      throwsA(isA<UnsupportedError>()),
    );
    expect(calls.map((call) => call.method), [
      'prepareCenter',
      'releaseTicket',
    ]);
    expect(calls.last.arguments, {'ticket': ticket});
    await bridge.close();
  }, skip: !Platform.isWindows);

  test(
    'missing engine scope releases ticket without claiming an unscoped center',
    () async {
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return call.method == 'prepareCenter' ? {'ticket': 31} : null;
      });
      final bridge = NoteSyncAndroidIdentityBridge();
      final core = loadNoteSyncSdk(
        packagedLibraryPath: File(
          'third_party/globalsend_sdk/windows/globalsend_sdk.dll',
        ).absolute.path,
      );
      await expectLater(
        bridge.claimCenter(
          core: core,
          profile: NoteSyncProfile(
            origin: 'https://center.test',
            prefix: '/gs',
            instanceId: 'center',
            issuerPublicKeyPem: 'PUBLIC',
            installationId: 'original',
          ),
          statePath: 'provider/sync-sdk-v1/identity-state',
        ),
        throwsStateError,
      );
      expect(calls, ['prepareCenter', 'releaseTicket']);
      expect(() => bridge.engineOwnerScope, throwsStateError);
      await bridge.close();
    },
    skip: !Platform.isWindows,
  );

  test(
    'close failure retains retry and then prevents new operations',
    () async {
      var closes = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method != 'closeIdentity') {
          fail('Unexpected new operation after closing');
        }
        if (++closes == 1) {
          throw PlatformException(code: 'busy', message: '等待身份操作完成');
        }
        return null;
      });
      final bridge = NoteSyncAndroidIdentityBridge();
      await expectLater(bridge.close(), throwsA(isA<PlatformException>()));
      await bridge.close();
      await bridge.close();
      expect(closes, 2);
      await expectLater(
        bridge.fetchTrust(origin: 'https://center.test', prefix: ''),
        throwsStateError,
      );
    },
  );
}
