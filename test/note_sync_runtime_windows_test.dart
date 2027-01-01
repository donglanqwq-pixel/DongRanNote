import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/platform/note_sync_runtime_windows.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';
import 'package:lightweight_notes/data/note_sync_profile.dart';
import 'package:lightweight_notes/platform/note_sync_runtime_identity.dart';

void main() {
  test('Apple scope cannot enter the Windows identity path or create private state', () async {
    final core = loadNoteSyncSdk(
      packagedLibraryPath: File(
        'third_party/globalsend_sdk/windows/globalsend_sdk.dll',
      ).absolute.path,
    );
    final root = Directory(
      'artifacts/reports/verification/foreign-apple-scope-${DateTime.now().microsecondsSinceEpoch}',
    );
    await expectLater(
      NoteSyncRuntimeIdentity.open(
        core: core,
        profile: NoteSyncProfile(
          origin: 'https://127.0.0.1:1',
          prefix: '',
          instanceId: 'not-contacted',
          issuerPublicKeyPem: 'not-read',
          installationId: 'not-created',
        ),
        root: root.absolute.path,
        create: true,
        appleEngineOwnerScope: 1,
      ),
      throwsArgumentError,
    );
    expect(await root.exists(), isFalse);
  }, skip: !Platform.isWindows);

  test('native per-address listener pairs share one attachment port', () {
    final core = loadNoteSyncSdk(
      packagedLibraryPath: File(
        'third_party/globalsend_sdk/windows/globalsend_sdk.dll',
      ).absolute.path,
    );
    final listeners = <NativeWindowsBatchListener>[];
    try {
      final firstControl = core.openWindowsBatchListener(
        bindAddress: '127.0.0.1',
      );
      listeners.add(firstControl);
      final firstSource = core.openWindowsBatchListener(
        bindAddress: '127.0.0.1',
      );
      listeners.add(firstSource);
      final secondControl = core.openWindowsBatchListener(
        bindAddress: '127.0.0.2',
      );
      listeners.add(secondControl);
      final secondSource = core.openWindowsBatchListener(
        bindAddress: '127.0.0.2',
        port: firstSource.port,
      );
      listeners.add(secondSource);
      expect(firstControl.port, greaterThan(0));
      expect(secondControl.port, greaterThan(0));
      expect(secondSource.port, firstSource.port);
    } finally {
      for (final listener in listeners.reversed) {
        listener.close();
      }
    }
  }, skip: !Platform.isWindows);

  test('unregistered native actor reports owned status and closes without identity', () async {
    final root = await Directory('build').createTemp('sync-actor-');
    final events = ReceivePort(), exits = ReceivePort();
    final stream = StreamIterator<dynamic>(events);
    addTearDown(() async {
      await stream.cancel();
      events.close();
      exits.close();
      await root.delete(recursive: true);
    });
    await Isolate.spawn(noteSyncWindowsRuntime, (
      events.sendPort,
      {
        'sdkRoot': root.absolute.path,
        'dllPath': File('third_party/globalsend_sdk/windows/globalsend_sdk.dll')
            .absolute
            .path,
      },
    ), onExit: exits.sendPort);
    expect(await stream.moveNext(), isTrue);
    final ready = (stream.current as Map)['ready'] as Map;
    expect(ready['registered'], isFalse);
    expect(ready['supportsImageRelay'], isTrue,
        reason: 'The bundled Windows SDK must include image relay.');
    expect(ready.containsKey('deviceId'), isFalse);
    final requests = ready['requests'] as SendPort;
    requests.send({'id': 1, 'op': 'status'});
    expect(await stream.moveNext(), isTrue);
    final event = stream.current as Map;
    expect(event['event'], 'status');
    expect((event['value'] as Map)['registered'], isFalse);
    expect(await stream.moveNext(), isTrue);
    expect((stream.current as Map)['ok'], isTrue);
    expect(await File('${root.path}/profile.json').exists(), isFalse);
    (ready['drain'] as SendPort).send(null);
    requests.send({'id': 2, 'op': 'close'});
    expect(await stream.moveNext(), isTrue);
    expect((stream.current as Map)['id'], 2);
    await exits.first.timeout(const Duration(seconds: 5));
  }, skip: !Platform.isWindows);
}
