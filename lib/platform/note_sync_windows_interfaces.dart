import 'dart:ffi';

import 'note_sync_addresses.dart' show NoteSyncLocalInterface;

// Prefixes of IP_ADAPTER_ADDRESSES_LH / IP_ADAPTER_UNICAST_ADDRESS_LH from
// Windows SDK IPTypes.h. The OS allocates their full records in our buffer.
final class _Adapter extends Struct {
  @Uint64()
  external int alignment;
  external Pointer<_Adapter> next;
  external Pointer<Uint8> adapterName;
  external Pointer<_Unicast> firstUnicast;
  external Pointer<Void> firstAnycast;
  external Pointer<Void> firstMulticast;
  external Pointer<Void> firstDnsServer;
  external Pointer<Uint16> dnsSuffix;
  external Pointer<Uint16> description;
  external Pointer<Uint16> friendlyName;
  @Array(8)
  external Array<Uint8> physicalAddress;
  @Uint32()
  external int physicalAddressLength;
  @Uint32()
  external int flags;
  @Uint32()
  external int mtu;
  @Uint32()
  external int ifType;
  @Uint32()
  external int operStatus;
}

final class _SocketAddress extends Struct {
  external Pointer<Uint8> address;
  @Int32()
  external int length;
}

final class _Unicast extends Struct {
  @Uint64()
  external int alignment;
  external Pointer<_Unicast> next;
  external _SocketAddress socket;
  @Int32()
  external int prefixOrigin;
  @Int32()
  external int suffixOrigin;
  @Int32()
  external int dadState;
}

String _wide(Pointer<Uint16> pointer) {
  if (pointer == nullptr) return '';
  final units = <int>[];
  for (var i = 0; i < 32768 && pointer[i] != 0; i++) {
    units.add(pointer[i]);
  }
  return String.fromCharCodes(units);
}

List<NoteSyncLocalInterface> readNoteSyncWindowsInterfaces() {
  final kernel = DynamicLibrary.open('kernel32.dll');
  final heap = kernel
      .lookupFunction<Pointer<Void> Function(), Pointer<Void> Function()>(
        'GetProcessHeap',
      )();
  final allocate = kernel
      .lookupFunction<
        Pointer<Void> Function(Pointer<Void>, Uint32, UintPtr),
        Pointer<Void> Function(Pointer<Void>, int, int)
      >('HeapAlloc');
  final free = kernel
      .lookupFunction<
        Int32 Function(Pointer<Void>, Uint32, Pointer<Void>),
        int Function(Pointer<Void>, int, Pointer<Void>)
      >('HeapFree');
  final get = DynamicLibrary.open('iphlpapi.dll')
      .lookupFunction<
        Uint32 Function(
          Uint32,
          Uint32,
          Pointer<Void>,
          Pointer<_Adapter>,
          Pointer<Uint32>,
        ),
        int Function(
          int,
          int,
          Pointer<Void>,
          Pointer<_Adapter>,
          Pointer<Uint32>,
        )
      >('GetAdaptersAddresses');
  final length = allocate(heap, 8, sizeOf<Uint32>()).cast<Uint32>();
  if (length == nullptr) throw StateError('无法读取本机网络接口');
  Pointer<Void> buffer = nullptr;
  try {
    length.value = 15000;
    for (var attempt = 0; attempt < 3; attempt++) {
      buffer = allocate(heap, 8, length.value);
      if (buffer == nullptr) throw StateError('无法读取本机网络接口');
      // AF_INET, skip anycast/multicast/DNS; retain unicast DAD state.
      final status = get(2, 2 | 4 | 8, nullptr, buffer.cast(), length);
      if (status == 111) {
        free(heap, 0, buffer);
        buffer = nullptr;
        continue;
      }
      if (status == 232) return []; // ERROR_NO_DATA
      if (status != 0) throw StateError('本机网络接口读取失败（$status）');
      final result = <NoteSyncLocalInterface>[];
      for (var p = buffer.cast<_Adapter>(); p != nullptr; p = p.ref.next) {
        final adapter = p.ref;
        final addresses = <String>[];
        for (var u = adapter.firstUnicast; u != nullptr; u = u.ref.next) {
          final row = u.ref;
          // IpDadStatePreferred only. Deprecated Wi-Fi addresses survive in
          // Dart's enumeration after disconnect and must not be advertised.
          if (row.dadState != 4 || row.socket.length < 8) continue;
          final socket = row.socket.address;
          if (socket == nullptr || socket.cast<Uint16>().value != 2) continue;
          addresses.add([for (var i = 4; i < 8; i++) socket[i]].join('.'));
        }
        result.add(
          NoteSyncLocalInterface(
            name:
                '${_wide(adapter.friendlyName)} ${_wide(adapter.description)}',
            addresses: addresses,
            up: adapter.operStatus == 1,
            physical: adapter.ifType == 6 || adapter.ifType == 71,
          ),
        );
      }
      return result;
    }
    throw StateError('本机网络接口持续变化，请重试');
  } finally {
    if (buffer != nullptr) free(heap, 0, buffer);
    free(heap, 0, length.cast());
  }
}
