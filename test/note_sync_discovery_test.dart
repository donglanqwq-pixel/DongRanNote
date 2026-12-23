import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:globalsend_native/globalsend_native.dart';
import 'package:lightweight_notes/platform/note_sync_discovery.dart';

const _address = '172.23.192.1';
final _libraryPath = File(
  'third_party/globalsend_sdk/windows/globalsend_sdk.dll',
).absolute.path;

bool _isPacket(NativeDiscoveryDatagram packet, int marker) =>
    packet.bytes.length == 3 &&
    packet.bytes[0] == 71 &&
    packet.bytes[1] == 83 &&
    packet.bytes[2] == marker;

Future<NativeDiscoveryDatagram?> _receive(NativeDiscoveryUdpWork work) {
  final path = _libraryPath;
  return Isolate.run(
    () =>
        GlobalSendNative.open(path)
            .receiveDiscoveryUdpWork(work, timeoutMs: 200),
  );
}

void main() {
  test('close drains a real waiting receive and is repeatable', () async {
    final errors = <Object>[];
    final discovery = await NoteSyncDiscovery.open(
      core: GlobalSendNative.open(_libraryPath),
      libraryPath: _libraryPath,
      interfaceIpv4: [_address],
      announcement: (_) async => null,
      onDatagram: (_) async {},
      onError: (error, _) => errors.add(error),
    );
    addTearDown(discovery.close);
    expect(discovery.active, isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await Future.wait([discovery.close(), discovery.close()])
        .timeout(const Duration(seconds: 3));
    await discovery.close();
    expect(discovery.active, isFalse);
    expect(discovery.start, throwsStateError);
    expect(errors, isEmpty);
  }, skip: !Platform.isWindows);

  test(
    'close does not wait for a datagram callback behind the center gate',
    () async {
      final entered = Completer<NativeDiscoveryDatagram>();
      final release = Completer<void>();
      final callbackDone = Completer<void>();
      final errors = <Object>[];
      var calls = 0;
      final discovery = await NoteSyncDiscovery.open(
        core: GlobalSendNative.open(_libraryPath),
        libraryPath: _libraryPath,
        interfaceIpv4: [_address],
        announcement: (_) async => Uint8List.fromList([71, 83, 1]),
        onDatagram: (datagram) async {
          // Other active SDK hosts may announce on the shared multicast port.
          if (!_isPacket(datagram, 1)) return;
          calls++;
          entered.complete(datagram);
          await release.future;
          callbackDone.complete();
        },
        onError: (error, _) => errors.add(error),
      );
      addTearDown(() async {
        if (!release.isCompleted) release.complete();
        await discovery.close();
      });
      final packet = await entered.future.timeout(const Duration(seconds: 5));
      expect(packet.bytes, [71, 83, 1]);
      expect(packet.actualSourceIp, _address);
      await discovery.close().timeout(const Duration(seconds: 3));
      expect(callbackDone.isCompleted, isFalse);
      release.complete();
      await callbackDone.future;
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(calls, 1);
      expect(discovery.active, isFalse);
      expect(errors, isEmpty);
      await discovery.close();
    },
    skip: !Platform.isWindows,
  );

  test(
    'a rejected datagram callback is reported and receiving continues',
    () async {
      final rejected = Completer<void>();
      final received = Completer<void>();
      final core = GlobalSendNative.open(_libraryPath);
      final failure = StateError('rejected discovery fixture');
      final errors = <Object>[];
      final discovery = await NoteSyncDiscovery.open(
        core: core,
        libraryPath: _libraryPath,
        interfaceIpv4: [_address],
        announcement: (_) async => Uint8List.fromList([71, 83, 3]),
        onDatagram: (packet) async {
          if (_isPacket(packet, 3)) throw failure;
          if (_isPacket(packet, 4) && !received.isCompleted) {
            received.complete();
          }
        },
        onError: (error, _) {
          errors.add(error);
          if (!rejected.isCompleted) rejected.complete();
        },
      );
      addTearDown(discovery.close);
      await rejected.future.timeout(const Duration(seconds: 5));
      final sender = core.openDiscoveryUdp(interfaceIpv4: [_address]);
      try {
        sender.send(_address, Uint8List.fromList([71, 83, 4]));
        await received.future.timeout(const Duration(seconds: 5));
      } finally {
        sender.close();
      }
      expect(errors, [same(failure)]);
      await discovery.close();
    },
    skip: !Platform.isWindows,
  );

  test(
    'late announcement never sends or reopens a closed native socket',
    () async {
      final entered = Completer<void>();
      final release = Completer<Uint8List?>();
      final errors = <Object>[];
      var announcements = 0;
      final core = GlobalSendNative.open(_libraryPath);
      final discovery = await NoteSyncDiscovery.open(
        core: core,
        libraryPath: _libraryPath,
        interfaceIpv4: [_address],
        announcement: (_) {
          announcements++;
          entered.complete();
          return release.future;
        },
        onDatagram: (_) async {},
        onError: (error, _) => errors.add(error),
      );
      addTearDown(() async {
        if (!release.isCompleted) release.complete(null);
        await discovery.close();
      });
      await entered.future;
      await discovery.close().timeout(const Duration(seconds: 3));
      // A fresh native observer proves the late callback did not multicast.
      final observer = core.openDiscoveryUdp(interfaceIpv4: [_address]);
      try {
        release.complete(Uint8List.fromList([71, 83, 2]));
        await Future<void>.delayed(const Duration(milliseconds: 30));
        final deadline = DateTime.now().add(const Duration(milliseconds: 400));
        do {
          final packet = await _receive(observer.toWork());
          if (packet != null) expect(_isPacket(packet, 2), isFalse);
        } while (DateTime.now().isBefore(deadline));
      } finally {
        observer.close();
      }
      expect(announcements, 1);
      expect(discovery.active, isFalse);
      expect(errors, isEmpty);
      await discovery.close();
    },
    skip: !Platform.isWindows,
  );
}
