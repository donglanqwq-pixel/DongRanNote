import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/platform/note_sync_android_identity_bridge.dart';
import 'package:lightweight_notes/platform/note_sync_android_local_relay.dart';
import 'package:lightweight_notes/platform/note_sync_local_enrollment.dart';
import 'package:lightweight_notes/data/note_sync_profile.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const identityChannel = MethodChannel('lightweight_notes/sync_identity');
  tearDown(() => messenger.setMockMethodCallHandler(identityChannel, null));
  Uint8List encoded(Object value) =>
      Uint8List.fromList(utf8.encode(jsonEncode(value)));
  final app = {'applicationId': 'moe.example.app', 'apkSignerSha256': 'a' * 64};

  test(
    'scope keeps CAS and complete release pins without inventing defaults',
    () {
      final scope = NoteSyncLocalScope.decode(
        encoded({
          'revision': 42,
          'apps': [app],
        }),
      );
      expect(scope.apps.single.apkSignerSha256, 'a' * 64);
      expect(jsonDecode(utf8.decode(scope.approvedChange([]))), {
        'expectedRevision': 42,
        'apps': [],
      });
      for (final invalid in [
        {'revision': -1, 'apps': []},
        {'revision': 1.5, 'apps': []},
        {
          'revision': 1,
          'apps': [app, app],
        },
        {
          'revision': 1,
          'apps': [
            {'applicationId': 'moe.example.app', 'apkSignerSha256': 'fake'},
          ],
        },
        {'revision': 1, 'apps': [], 'extra': true},
      ]) {
        expect(
          () => NoteSyncLocalScope.decode(encoded(invalid)),
          throwsFormatException,
        );
      }
    },
  );

  test('local join passes only original owner and pinned address; failures never enroll', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(identityChannel, (call) async {
      calls.add(call);
      throw PlatformException(code: 'local_unavailable');
    });
    final bridge = NoteSyncAndroidIdentityBridge();
    await expectLater(
      bridge.joinLocal(
        centerId: 9007199254740993,
        profile: NoteSyncProfile(
          origin: 'https://example.test',
          prefix: '/gs',
          instanceId: 'pinned',
          issuerPublicKeyPem: 'PUBLIC',
          installationId: 'original',
        ),
      ),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('打开任一已关联应用'),
        ),
      ),
    );
    expect(calls.single.method, 'localJoin');
    expect(calls.single.arguments, {
      'centerId': 9007199254740993,
      'origin': 'https://example.test',
      'prefix': '/gs',
      'instanceId': 'pinned',
    });
  });

  test(
    'native witness receives original snapshot with no code or caller payload',
    () async {
      messenger.setMockMethodCallHandler(identityChannel, (call) async {
        expect(call.method, 'localWitness');
        expect(call.arguments, {
          'centerId': 17,
          'requestId': 9007199254740993,
          'centerUrl': 'https://example.test/gs',
          'instanceId': 'pinned',
          'deviceId': 'same-device',
          'hasRegistration': true,
        });
        return true;
      });
      await NoteSyncAndroidIdentityBridge().localWitness(
        centerId: 17,
        requestId: 9007199254740993,
        centerUrl: 'https://example.test/gs',
        instanceId: 'pinned',
        deviceId: 'same-device',
        hasRegistration: true,
      );
    },
  );

  test(
    'root relay drains admitted callbacks and rejects malformed tokens',
    () async {
      final gate = Completer<void>();
      const channel = MethodChannel('test/sync_local_relay');
      final received = <int>[];
      final relay = NoteSyncAndroidLocalRelay((id) async {
        received.add(id);
        await gate.future;
      }, channel: channel);
      Future<ByteData?> incoming(Object id) {
        final done = Completer<ByteData?>();
        messenger.handlePlatformMessage(
          channel.name,
          const StandardMethodCodec().encodeMethodCall(
            MethodCall('witness', {'requestId': id}),
          ),
          done.complete,
        );
        return done.future;
      }

      final invalid = await incoming(1.5);
      expect(
        () => const StandardMethodCodec().decodeEnvelope(invalid!),
        throwsA(isA<PlatformException>()),
      );
      final active = incoming(9007199254740993);
      await Future<void>.delayed(Duration.zero);
      expect(received, [9007199254740993]);
      var closed = false;
      final closing = relay.close().then((_) => closed = true);
      await Future<void>.delayed(Duration.zero);
      expect(closed, isFalse);
      gate.complete();
      await active;
      await closing;
      expect(closed, isTrue);
    },
  );
}
