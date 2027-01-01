import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:math' show Random;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

final _random = Random.secure();
String newObjectNonce() => List.generate(
  16,
  (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
).join();

// Only an opening record crosses the directory-send boundary; subsequent
// turns run on the same authenticated stream.
final _idPattern = RegExp(r'^[A-Za-z0-9][A-Za-z0-9.::_-]{0,127}$');
Uint8List objectOpening(String space, String from, String to) {
  final bytes = BytesBuilder(copy: false)..add(ascii.encode('GSO2'));
  for (final id in [space, from, to, newObjectNonce()]) {
    if (!_idPattern.hasMatch(id)) throw ArgumentError('Invalid object scope');
    bytes.add((ByteData(4)..setUint32(0, id.length)).buffer.asUint8List());
    bytes.add(ascii.encode(id));
  }
  bytes.addByte(1);
  return bytes.takeBytes();
}

typedef _Notify = Void Function(Int64);
typedef _BindN = Int32 Function(
  Uint64,
  Uint64,
  Pointer<NativeFunction<_Notify>>,
  Uint32,
  Pointer<Uint64>,
);
typedef _BindD = int Function(
  int,
  int,
  Pointer<NativeFunction<_Notify>>,
  int,
  Pointer<Uint64>,
);
typedef _ReadN = Int32 Function(
  Uint64,
  Int64,
  Pointer<Uint8>,
  Size,
  Pointer<Size>,
  Pointer<Int32>,
);
typedef _ReadD = int Function(
  int,
  int,
  Pointer<Uint8>,
  int,
  Pointer<Size>,
  Pointer<Int32>,
);
typedef _ReplyN = Int32 Function(Uint64, Int64, Int32, Pointer<Uint8>, Size);
typedef _ReplyD = int Function(int, int, int, Pointer<Uint8>, int);
typedef _CloseN = Int32 Function(Uint64);
typedef _CloseD = int Function(int);

/// Bridges native TLS worker turns to async business work on this isolate.
///
/// Construct on a business isolate distinct from the isolate synchronously
/// calling native send/listen. [step] returns empty bytes to finish normally.
/// Empty input starts an initiating connection; receivers first see hello.
/// [onEnded] runs in order after the final step, including connection failure.
/// On every hello, reset connection-local state; durable receipts belong to the
/// business transaction, not this bridge. No SDK store lock is held by a turn.
class ObjectTurnBridge {
  static const int maxFrameBytes = 128 * 1024 * 1024 + 64 * 1024;
  final Future<Uint8List> Function(Uint8List) _step;
  final FutureOr<void> Function(bool success)? _onEnded;
  late final _ReadD _read;
  late final _ReplyD _reply;
  late final _CloseD _close;
  late final NativeCallable<_Notify> _listener;
  int _bridge = 0;
  bool _closed = false;
  bool _connectionActive = false;
  Future<void> _tail = Future<void>.value();

  ObjectTurnBridge(
    DynamicLibrary library,
    int storeHandle,
    int round,
    Future<Uint8List> Function(Uint8List input) step, {
    FutureOr<void> Function(bool success)? onEnded,
    Duration stepTimeout = const Duration(minutes: 2),
  }) : this._(
         library,
         storeHandle,
         round,
         step,
         onEnded,
         stepTimeout,
         'gs_object_turn_bind',
       );

  /// A separate authenticated endpoint, not a notebook exchange round.
  ObjectTurnBridge.imageEdit(
    DynamicLibrary library,
    int storeHandle,
    Future<Uint8List> Function(Uint8List input) step, {
    required bool receiver,
    FutureOr<void> Function(bool success)? onEnded,
  }) : this._(
         library,
         storeHandle,
         receiver ? 2 : 1,
         step,
         onEnded,
         const Duration(seconds: 10),
         'gs_image_edit_turn_bind',
       );

  int get imageEditRound => _bridge;

  ObjectTurnBridge._(
    DynamicLibrary library,
    int storeHandle,
    int round,
    this._step,
    this._onEnded,
    Duration stepTimeout,
    String symbol,
  ) {
    final timeout = stepTimeout.inMilliseconds;
    if (timeout < 1 || timeout > 300000) {
      throw ArgumentError.value(
        stepTimeout,
        'stepTimeout',
        'Must be 1..300000 ms',
      );
    }
    final bind = library.lookupFunction<_BindN, _BindD>(symbol);
    _read = library.lookupFunction<_ReadN, _ReadD>('gs_object_turn_read');
    _reply = library.lookupFunction<_ReplyN, _ReplyD>('gs_object_turn_reply');
    _close = library.lookupFunction<_CloseN, _CloseD>('gs_object_turn_close');
    _listener = NativeCallable<_Notify>.listener(_notify);
    final handle = calloc<Uint64>();
    try {
      final status = bind(
        storeHandle,
        round,
        _listener.nativeFunction,
        timeout,
        handle,
      );
      if (status != 0) throw StateError('Object turn bind failed ($status)');
      _bridge = handle.value;
    } catch (_) {
      _listener.close();
      rethrow;
    } finally {
      calloc.free(handle);
    }
  }

  /// Completes after queued business work and cleanup have returned.
  /// Native timeout/cancellation cannot forcibly interrupt an app Future.
  Future<void> get drained => _tail;

  void _notify(int ticket) {
    if (_closed) return;
    _tail = _tail.then((_) => _turn(ticket));
  }

  Future<void> _turn(int ticket) async {
    if (_closed) return;
    final required = calloc<Size>();
    final kind = calloc<Int32>();
    Pointer<Uint8> input = nullptr;
    try {
      var status = _read(_bridge, ticket, nullptr, 0, required, kind);
      if (status != 0 && status != 7) return; // Cancelled/expired notification.
      if (required.value > maxFrameBytes) {
        _reply(_bridge, ticket, 11, nullptr, 0);
        return;
      }
      if (kind.value != 0) {
        _connectionActive = false;
        await _onEnded?.call(kind.value == 1);
        return;
      }
      Uint8List bytes = Uint8List(0);
      if (required.value != 0) {
        input = calloc<Uint8>(required.value);
        status = _read(_bridge, ticket, input, required.value, required, kind);
        if (status != 0) return;
        bytes = Uint8List.fromList(input.asTypedList(required.value));
        calloc.free(input);
        input = nullptr;
      }
      _connectionActive = true;
      final output = await _step(bytes);
      if (_closed) return;
      if (output.length > maxFrameBytes) {
        _reply(_bridge, ticket, 11, nullptr, 0);
        return;
      }
      Pointer<Uint8> response = nullptr;
      try {
        if (output.isNotEmpty) {
          response = calloc<Uint8>(output.length);
          response.asTypedList(output.length).setAll(0, output);
        }
        _reply(_bridge, ticket, 0, response, output.length);
      } finally {
        if (response != nullptr) calloc.free(response);
      }
    } catch (_) {
      if (!_closed) _reply(_bridge, ticket, 3, nullptr, 0);
    } finally {
      if (input != nullptr) calloc.free(input);
      calloc.free(required);
      calloc.free(kind);
    }
  }

  /// Cancels outstanding native waits before detaching the Dart listener.
  /// Safe after the round/store has ended. Does not close the owning store.
  void close() {
    if (_closed) return;
    _closed = true;
    _close(_bridge);
    _listener.close();
    _tail = _tail.then((_) async {
      if (!_connectionActive) return;
      _connectionActive = false;
      try {
        await _onEnded?.call(false);
      } catch (_) {
        // Cleanup cannot turn cancellation back into a successful receipt.
      }
    });
  }
}
