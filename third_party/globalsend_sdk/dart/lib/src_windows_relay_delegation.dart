part of 'globalsend_native.dart';

enum NativeWindowsRelayDelegationState {
  unavailable,
  waiting,
  custody,
  declined,
  stopped,
}

final class NativeWindowsRelayExecutor {
  const NativeWindowsRelayExecutor({
    required this.installationId,
    required this.executable,
    required this.approvedImage,
  });

  final String installationId, executable, approvedImage;
}

final class _WindowsRelaySource extends Struct {
  @UintPtr()
  external int structSize;
  external _IdentityView batchId;
  external _IdentityView targetDeviceId;
  external _IdentityView executorInstallationId;
  external _IdentityView executable;
  external _IdentityView approvedImage;
}

extension NativeWindowsRelayDelegation on GlobalSendNative {
  bool get supportsWindowsRelayDelegation =>
      abiVersion >= 0x10056 &&
      _library.providesSymbol('gs_windows_relay_request') &&
      _library.providesSymbol('gs_windows_relay_advance') &&
      _library.providesSymbol('gs_windows_relay_inspect_executable');

  /// Capture once at trusted executable selection, then persist with the
  /// selected path. Do not recapture it on every retry.
  String captureWindowsRelayExecutorImage(String executable) {
    if (!supportsWindowsRelayDelegation) {
      throw const GlobalSendNativeException(4);
    }
    final capture = _library
        .lookupFunction<
          Int32 Function(
            _IdentityView,
            Pointer<Uint8>,
            UintPtr,
            Pointer<UintPtr>,
          ),
          int Function(_IdentityView, Pointer<Uint8>, int, Pointer<UintPtr>)
        >('gs_windows_relay_inspect_executable');
    return using((a) {
      final output = a<Uint8>(80);
      final size = a<UintPtr>();
      final input = _identityBytes(utf8.encode(executable), a);
      final status = capture(input, output, 80, size);
      if (status != 0) throw GlobalSendNativeException(status);
      return ascii.decode(output.asTypedList(size.value));
    });
  }

  /// Run on a worker using the original live [work] owners. Call with
  /// [request] only after explicit delegation; otherwise continue the same
  /// binding. A custody result is distinct from an applied receipt.
  NativeWindowsRelayDelegationState stepWindowsRelayDelegation(
    NativeDispatchWork work, {
    required String batchId,
    required String targetDeviceId,
    required NativeWindowsRelayExecutor executor,
    bool request = false,
  }) {
    if (!supportsWindowsRelayDelegation) {
      throw const GlobalSendNativeException(4);
    }
    final step = _library
        .lookupFunction<
          Int32 Function(
            Uint64,
            Uint64,
            Pointer<_WindowsRelaySource>,
            Pointer<Int32>,
          ),
          int Function(int, int, Pointer<_WindowsRelaySource>, Pointer<Int32>)
        >(request ? 'gs_windows_relay_request' : 'gs_windows_relay_advance');
    return using((a) {
      final input = a<_WindowsRelaySource>();
      input.ref
        ..structSize = sizeOf<_WindowsRelaySource>()
        ..batchId = _batchText(batchId, a)
        ..targetDeviceId = _batchText(targetDeviceId, a)
        ..executorInstallationId = _batchText(executor.installationId, a)
        ..executable = _identityBytes(utf8.encode(executor.executable), a)
        ..approvedImage = _identityBytes(
          ascii.encode(executor.approvedImage),
          a,
        );
      final result = a<Int32>();
      final status = step(work.storeId, work.centerId, input, result);
      if (status != 0) throw GlobalSendNativeException(status);
      return NativeWindowsRelayDelegationState.values[result.value];
    });
  }
}
