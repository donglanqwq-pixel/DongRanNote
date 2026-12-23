part of 'globalsend_native.dart';

enum NativeInboundTransport { unknown, direct, relay }

/// Authenticated identity recorded with first durable receipt of this batch.
final class NativeInboundBatchSource {
  const NativeInboundBatchSource({
    required this.batchId,
    required this.instanceId,
    required this.groupId,
    required this.deviceId,
    required this.applicationId,
    required this.installationId,
    required this.replicaId,
    required this.certificateSha256,
    this.transport = NativeInboundTransport.unknown,
  });

  final String batchId, instanceId, groupId, deviceId;
  final String applicationId, installationId, replicaId, certificateSha256;
  final NativeInboundTransport transport;

  NativeInboundBatchSource._json(Map<String, dynamic> json)
    : batchId = json['batchId'] as String,
      instanceId = json['instanceId'] as String,
      groupId = json['groupId'] as String,
      deviceId = json['deviceId'] as String,
      applicationId = json['applicationId'] as String,
      installationId = json['installationId'] as String,
      replicaId = json['replicaId'] as String,
      certificateSha256 = json['certificateSha256'] as String,
      transport = switch (json['transport']) {
        'direct' => NativeInboundTransport.direct,
        'relay' => NativeInboundTransport.relay,
        _ => NativeInboundTransport.unknown,
      };
}

extension NativeBatchSourceOperations on NativeBatchStore {
  /// Local lookup only. Null means absent batch or legacy receipt without source.
  NativeInboundBatchSource? inboundSource({
    required String sourceReplicaId,
    required String batchId,
  }) {
    _requireLive();
    final library = _api.library;
    final version = library.lookupFunction<Uint32 Function(), int Function()>(
      'gs_sdk_abi_version',
    )();
    final features = library.lookupFunction<Uint64 Function(), int Function()>(
      'gs_sdk_features',
    )();
    if (version >> 16 != 1 ||
        (version & 0xffff) < 32 ||
        (features & 262144) == 0) {
      throw GlobalSendNativeException(NativeCallStatus.notSupported.index);
    }
    final source = library
        .lookupFunction<
          Int32 Function(
            Uint64,
            _IdentityView,
            _IdentityView,
            Pointer<Void>,
            Pointer<NativeFunction<_MetadataSinkC>>,
          ),
          int Function(
            int,
            _IdentityView,
            _IdentityView,
            Pointer<Void>,
            Pointer<NativeFunction<_MetadataSinkC>>,
          )
        >('gs_batch_inbound_source');
    return using((arena) {
      final replica = _batchText(sourceReplicaId, arena);
      final batch = _batchText(batchId, arena);
      final json = _readMetadata(
        (sink) => source(_handle, replica, batch, nullptr, sink),
        allowAbsent: true,
      );
      return json == null ? null : NativeInboundBatchSource._json(json);
    });
  }
}
