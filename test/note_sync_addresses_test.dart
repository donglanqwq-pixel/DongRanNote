import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/platform/note_sync_addresses.dart';
import 'package:lightweight_notes/platform/note_sync_windows_interfaces.dart';

void main() {
  test('physical LAN and usable hotspot precede VPN; stale/fake stay out', () {
    final selected = selectNoteSyncAddresses(const [
      NoteSyncLocalInterface(name: 'tun0', addresses: ['198.18.0.1']),
      NoteSyncLocalInterface(name: 'VPN office', addresses: ['10.8.0.3']),
      NoteSyncLocalInterface(
        name: 'vEthernet (WSL)',
        addresses: ['172.23.192.1'],
        physical: true,
      ),
      NoteSyncLocalInterface(
        name: 'WLAN',
        addresses: ['10.195.106.234'],
        up: false,
        physical: true,
      ),
      NoteSyncLocalInterface(
        name: 'Ethernet',
        addresses: ['10.171.176.71'],
        physical: true,
      ),
      NoteSyncLocalInterface(
        name: 'Wi-Fi Direct',
        addresses: ['192.168.137.1'],
        physical: true,
      ),
      NoteSyncLocalInterface(name: 'wlan0', addresses: ['10.196.12.3']),
      NoteSyncLocalInterface(name: 'rmnet0', addresses: ['100.80.4.2']),
    ]);
    expect(selected.toList(), [
      '10.171.176.71',
      '192.168.137.1',
      '10.196.12.3',
      '10.8.0.3',
      '100.80.4.2',
    ]);
  });

  test('no same-subnet assumption or blanket private/VPN/virtual ban', () {
    expect(
      selectNoteSyncAddresses(const [
        NoteSyncLocalInterface(name: 'utun3', addresses: ['172.16.4.1']),
        NoteSyncLocalInterface(
          name: 'vEthernet external',
          addresses: ['192.168.5.1'],
        ),
        NoteSyncLocalInterface(name: 'wireguard', addresses: ['10.2.3.4']),
      ]),
      {'172.16.4.1', '192.168.5.1', '10.2.3.4'},
    );
  });

  test(
    'excludes non-unicast, link-local and fake pools; bound fixtures win',
    () {
      expect(
        selectNoteSyncAddresses(const [
          NoteSyncLocalInterface(
            name: 'wlan0',
            addresses: [
              '127.0.0.1',
              '0.0.0.0',
              '169.254.1.2',
              '224.0.0.1',
              '255.255.255.255',
              '198.19.255.254',
              '::1',
              '10.3.4.5',
            ],
          ),
        ]),
        {'10.3.4.5'},
      );
      expect(selectNoteSyncAddresses(const [], boundAddress: '172.23.192.1'), {
        '172.23.192.1',
      });
      expect(selectNoteSyncAddresses(const [], boundAddress: '127.0.0.1'), {
        '127.0.0.1',
      });
    },
  );

  test(
    'local failures back off independently of unchanged address polling',
    () {
      final retry = NoteSyncNetworkRetry();
      expect(retry.due(0), isTrue);
      retry.failed(0);
      expect(retry.due(3000), isFalse);
      expect(retry.due(5000), isTrue);
      retry.failed(5000);
      expect(retry.due(19999), isFalse);
      expect(retry.due(20000), isTrue);
      retry.reset();
      expect(retry.due(6000), isTrue);
    },
  );

  test('Windows adapter ABI returns owned interface values', () async {
    final rows = readNoteSyncWindowsInterfaces();
    expect(rows, isNotEmpty);
    for (final row in rows) {
      expect(row.name, isNotEmpty);
      for (final ip in row.addresses) {
        expect(InternetAddress.tryParse(ip)?.type, InternetAddressType.IPv4);
      }
    }
    final selected = await noteSyncLocalAddresses('0.0.0.0');
    expect(selected, selectNoteSyncAddresses(rows));
    print('sync eligible addresses: $selected');
  }, skip: !Platform.isWindows);
}
