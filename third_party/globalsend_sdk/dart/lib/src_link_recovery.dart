part of 'globalsend_native.dart';

typedef NativeRecoveredLinkMessage = ({
  NativeLinkEndpoint source,
  String requestId,
  NativeLinkKind kind,
  String content,
  int receivedAtMs,
});
typedef NativeLinkRecoveryPage = ({
  List<NativeRecoveredLinkMessage> messages,
  bool hasMore,
});
typedef _LinkRecoveredC = Void Function(
  Pointer<Void>,
  Pointer<_LinkEndpoint>,
  _IdentityView,
  Int32,
  _IdentityView,
  Int64,
);

extension GlobalSendLinkInboxRecovery on GlobalSendNative {
  bool get supportsLinkInboxRecovery =>
      supportsLinkStorage &&
      abiVersion >= 0x0001005e &&
      _library.providesSymbol('gs_link_inbox_recovery_open');

  /// Use the same scoped private inbox and local identity as the receiver.
  /// Work on a background isolate and close the scan in a finally block.
  NativeLinkInboxRecovery openLinkInboxRecovery({
    required String privateInboxRoot,
    required NativeLinkEndpoint localTarget,
  }) {
    if (!supportsLinkInboxRecovery) throw const GlobalSendNativeException(4);
    final open = _library
        .lookupFunction<
          Int32 Function(
            _IdentityView,
            Pointer<_LinkEndpoint>,
            Pointer<Uint64>,
          ),
          int Function(_IdentityView, Pointer<_LinkEndpoint>, Pointer<Uint64>)
        >('gs_link_inbox_recovery_open');
    return using((arena) {
      final handle = arena<Uint64>();
      _textCheck(
        open(
          _linkString(privateInboxRoot, _linkPathLimit, arena),
          _linkEndpoint(localTarget, arena),
          handle,
        ),
      );
      return NativeLinkInboxRecovery._(_library, handle.value);
    });
  }
}

final class NativeLinkInboxRecovery {
  NativeLinkInboxRecovery._(this._library, this._handle);

  final DynamicLibrary _library;
  final int _handle;
  bool _closed = false;

  /// An empty page is not necessarily the end. Persist the original message
  /// key idempotently; a cold scan can reread messages previously consumed.
  NativeLinkRecoveryPage next({int scanLimit = 32}) {
    if (_closed) throw StateError('Link recovery is closed');
    RangeError.checkValueInInterval(scanLimit, 1, 64, 'scanLimit');
    final next = _library
        .lookupFunction<
          Int32 Function(
            Uint64,
            Uint32,
            Pointer<Void>,
            Pointer<NativeFunction<_LinkRecoveredC>>,
            Pointer<Int32>,
          ),
          int Function(
            int,
            int,
            Pointer<Void>,
            Pointer<NativeFunction<_LinkRecoveredC>>,
            Pointer<Int32>,
          )
        >('gs_link_inbox_recovery_next');
    final messages = <NativeRecoveredLinkMessage>[];
    Object? error;
    StackTrace? trace;
    final emit = NativeCallable<_LinkRecoveredC>.isolateLocal((
      Pointer<Void> _,
      Pointer<_LinkEndpoint> source,
      _IdentityView id,
      int type,
      _IdentityView body,
      int receivedAtMs,
    ) {
      try {
        final kind = _linkMessageKind(type);
        messages.add((
          source: _copyEndpoint(source),
          requestId: _copyLinkId(id),
          kind: kind,
          content: _linkMessageBody(kind, body),
          receivedAtMs: receivedAtMs,
        ));
      } catch (failure, stack) {
        error = failure;
        trace = stack;
      }
    });
    try {
      return using((arena) {
        final more = arena<Int32>();
        _textCheck(
          next(_handle, scanLimit, nullptr, emit.nativeFunction, more),
        );
        if (error != null) Error.throwWithStackTrace(error!, trace!);
        return (
          messages: List.unmodifiable(messages),
          hasMore: more.value != 0,
        );
      });
    } finally {
      emit.close();
    }
  }

  void close() {
    if (_closed) return;
    final close = _library
        .lookupFunction<Int32 Function(Uint64), int Function(int)>(
          'gs_link_inbox_recovery_close',
        );
    _textCheck(close(_handle));
    _closed = true;
  }
}

NativeLinkKind _linkMessageKind(int type) => switch (type) {
  1 => NativeLinkKind.receiveLink,
  3 => NativeLinkKind.receiveText,
  _ => throw StateError('Not a native received message'),
};

String _linkMessageBody(NativeLinkKind kind, _IdentityView body) {
  final limit = kind == NativeLinkKind.receiveText
      ? _linkTextLimit
      : _linkUrlLimit;
  if (body.data == nullptr || body.length < 1 || body.length > limit) {
    throw StateError('Invalid native received message bytes');
  }
  return utf8.decode(body.data.asTypedList(body.length));
}
