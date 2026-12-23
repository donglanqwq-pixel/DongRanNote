import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:globalsend_native/globalsend_native.dart';
import 'package:lightweight_notes/platform/note_sync_discovery.dart';
import 'package:lightweight_notes/platform/note_sync_addresses.dart';

void main() {
  test(
    'real SDK keeps discovery usable after an unassigned interface fails',
    () async {
      final addresses = await noteSyncLocalAddresses('0.0.0.0');
      expect(addresses, isNotEmpty);
      final path = File('third_party/globalsend_sdk/windows/globalsend_sdk.dll')
          .absolute
          .path;
      final errors = <Object>[];
      final discovery = await NoteSyncDiscovery.open(
        core: GlobalSendNative.open(path),
        libraryPath: path,
        interfaceIpv4: [addresses.first, '192.0.2.254'],
        announcement: (_) async => null,
        onDatagram: (_) async {},
        onError: (error, _) => errors.add(error),
      );
      addTearDown(discovery.close);
      expect(discovery.active, isTrue);
      expect(discovery.coversAllInterfaces, isFalse);
      await discovery.close();
      expect(errors, isEmpty);
    },
    skip: !Platform.isWindows,
  );

  test('one bad multicast interface does not remove good interfaces', () async {
    var live = 0, peak = 0;
    final attempts = <List<String>>[];
    final opened = await openNoteSyncDiscoveryInterfaces<List<String>>(
      ['wifi', 'fake', 'vpn'],
      open: (interfaces) async {
        expect(live, 0);
        attempts.add(List.of(interfaces));
        if (interfaces.contains('fake')) {
          throw GlobalSendNativeException(NativeCallStatus.networkError.index);
        }
        live++;
        if (live > peak) peak = live;
        return interfaces;
      },
      close: (_) async {
        await Future<void>.delayed(Duration.zero);
        live--;
      },
    );
    expect(opened.interfaces, ['wifi', 'vpn']);
    expect(attempts.last, ['wifi', 'vpn']);
    expect(live, 1);
    expect(peak, 1);
  });

  test('working group opens once without probing', () async {
    var calls = 0;
    final opened = await openNoteSyncDiscoveryInterfaces<int>(
      ['wifi', 'vpn'],
      open: (_) => ++calls,
      close: (_) => fail('healthy group must not be closed'),
    );
    expect(calls, 1);
    expect(opened.interfaces, ['wifi', 'vpn']);
  });

  test('failed probe close prevents another owner opening', () async {
    var calls = 0;
    final failure = StateError('close pending');
    await expectLater(
      openNoteSyncDiscoveryInterfaces<int>(
        ['wifi', 'bad'],
        open: (interfaces) {
          calls++;
          if (interfaces.length > 1) {
            throw GlobalSendNativeException(
              NativeCallStatus.networkError.index,
            );
          }
          return calls;
        },
        close: (_) => throw failure,
      ),
      throwsA(
        isA<NoteSyncDiscoveryCloseFailure<int>>()
            .having((e) => e.owner, 'retained owner', 2)
            .having((e) => e.error, 'close error', same(failure)),
      ),
    );
    expect(calls, 2);
  });

  test('non-network open failure is not downgraded or retried', () async {
    var calls = 0;
    await expectLater(
      openNoteSyncDiscoveryInterfaces<int>(
        ['wifi', 'vpn'],
        open: (_) {
          calls++;
          throw GlobalSendNativeException(NativeCallStatus.busy.index);
        },
        close: (_) {},
      ),
      throwsA(isA<GlobalSendNativeException>()),
    );
    expect(calls, 1);
  });
}
