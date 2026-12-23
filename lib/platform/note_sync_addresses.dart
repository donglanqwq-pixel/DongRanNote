import 'dart:io';

import 'note_sync_windows_interfaces.dart';

/// Local interface facts only; this does not infer any peer route or subnet.
class NoteSyncLocalInterface {
  const NoteSyncLocalInterface({
    required this.name,
    required this.addresses,
    this.up = true,
    this.physical = false,
  });

  final String name;
  final List<String> addresses;
  final bool up, physical;
}

bool _usableAddress(String value) {
  final address = InternetAddress.tryParse(value);
  if (address == null ||
      address.type != InternetAddressType.IPv4 ||
      address.isLoopback ||
      address.isLinkLocal ||
      address.isMulticast) {
    return false;
  }
  final bytes = address.rawAddress;
  // Unspecified/reserved and VPN fake-IP benchmarking pools cannot be
  // advertised as this host's routable attachment/control endpoint.
  return bytes[0] != 0 &&
      bytes[0] < 240 &&
      !(bytes[0] == 198 && (bytes[1] == 18 || bytes[1] == 19));
}

int _priority(NoteSyncLocalInterface interface) {
  final name = interface.name.toLowerCase();
  if (interface.physical ||
      RegExp(r'^(wlan|wifi|wi-fi|eth|en\d|ap\d|swlan)').hasMatch(name)) {
    return 0;
  }
  // Preserve genuine VPN and cellular private endpoints after Wi-Fi/Ethernet.
  return 1;
}

Set<String> selectNoteSyncAddresses(
  Iterable<NoteSyncLocalInterface> interfaces, {
  String boundAddress = '0.0.0.0',
}) {
  // Explicit fixture/local bindings remain authoritative, including loopback.
  if (boundAddress != '0.0.0.0') return {boundAddress};
  final sorted =
      interfaces.where((interface) {
        final name = interface.name.toLowerCase();
        return interface.up &&
            !name.contains('wsl') &&
            !name.contains('default switch') &&
            !name.contains('docker') &&
            !RegExp(r'^veth[0-9a-f]+$').hasMatch(name) &&
            !name.contains('kernel debug');
      }).toList()..sort((a, b) {
        final priority = _priority(a).compareTo(_priority(b));
        return priority != 0 ? priority : a.name.compareTo(b.name);
      });
  return {
    for (final interface in sorted)
      for (final address in interface.addresses)
        if (_usableAddress(address)) address,
  };
}

Future<Set<String>> noteSyncLocalAddresses(String boundAddress) async {
  if (boundAddress != '0.0.0.0') return {boundAddress};
  final interfaces = Platform.isWindows
      ? readNoteSyncWindowsInterfaces()
      : [
          for (final nic in await NetworkInterface.list(
            type: InternetAddressType.IPv4,
          ))
            NoteSyncLocalInterface(
              name: nic.name,
              addresses: nic.addresses
                  .map((address) => address.address)
                  .toList(),
            ),
        ];
  return selectNoteSyncAddresses(interfaces);
}

/// Bounded retry opportunities for local resources, not SDK batch retry state.
class NoteSyncNetworkRetry {
  int _failures = 0;
  int _next = 0;
  bool due(int now) => now >= _next;
  void reset() {
    _failures = 0;
    _next = 0;
  }

  void failed(int now) {
    const delays = [5000, 15000, 30000, 60000];
    _next = now + delays[_failures.clamp(0, delays.length - 1)];
    _failures++;
  }
}
