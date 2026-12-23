part of 'globalsend_native.dart';

const _fileSenderInboxSpace = 'globalsend.files';

typedef NativeFileSenderGrant = NativeBatchWriteGrant;
typedef NativeFileSenderGrantPage = NativeBatchWriteGrantPage;

/// Same-process reference to a recipient and its file inbox. It has no close
/// operation and must not outlive either original owner.
final class NativeFileSenderWork {
  const NativeFileSenderWork._(this._center, this._store, this._group);
  final int _center, _store;
  final String _group;
}

extension NativeFileSenderWorkOwner on NativeCenterClient {
  NativeFileSenderWork createFileSenderWork({
    required NativeBatchStore receivingStore,
    required String groupId,
  }) {
    _requireLive();
    receivingStore._requireLive();
    _requireFileSenderWork(_api.core);
    _identityEncoded(groupId, _identityMaxIdBytes);
    if (receivingStore._spaceId != _fileSenderInboxSpace) {
      throw const GlobalSendNativeException(1);
    }
    return NativeFileSenderWork._(_handle, receivingStore._handle, groupId);
  }
}

extension NativeFileSenderExecutor on GlobalSendNative {
  bool get supportsFileSenderWork =>
      supportsFileTransfer &&
      supportsPeerCatalog &&
      supportsBatchWriteGrants &&
      _library.providesSymbol('gs_center_approve_file_sender');

  bool get supportsFileSenderGrantPages =>
      abiVersion >= 0x00010026 &&
      supportsFileSenderWork &&
      _library.providesSymbol('gs_center_list_file_sender_grants');

  /// Read the authenticated roster, not the advertised directory. This also
  /// finds send-only apps. Run on a worker with the original signer.
  Uint8List listFileSendersForWork(
    NativeFileSenderWork work, {
    NativeIdentitySigner? signer,
    String after = '',
  }) => _runFileSenderWork(work, (center, _) {
    _ensureFileSenderSession(center, signer);
    return center.listDeviceCatalogPage(work._group, after: after);
  });

  /// Invoke after confirming this exact installation, never as part of a
  /// network receive callback. The native core checks the expiry and CAS.
  NativeBatchGrantState approveFileSenderForWork(
    NativeFileSenderWork work, {
    required NativeLinkEndpoint sender,
    NativeIdentitySigner? signer,
    required int expiresAtMs,
    required NativeBatchGrantVersion expectedVersion,
  }) => _runFileSenderWork(work, (center, store) {
    _ensureFileSenderSession(center, signer);
    return center.approveFileSender(
      groupId: work._group,
      sender: sender,
      store: store,
      expiresAtMs: expiresAtMs,
      expectedVersion: expectedVersion,
      knownRevoked: _fileSenderRevocations(center, work._group),
    );
  });

  /// Point reads stay local even if the sender or center is unavailable.
  NativeBatchGrantState? getFileSenderGrantForWork(
    NativeFileSenderWork work, {
    required NativeLinkEndpoint sender,
  }) => _runFileSenderWork(
    work,
    (center, store) => center.getBatchWriteGrant(
      groupId: work._group,
      store: store,
      subject: sender,
      knownRevoked: _fileSenderRevocations(center, work._group),
    ),
  );

  /// Read local grants, including removed/offline installations, without a
  /// roster, signer or center session. Pass nextAfter to read the next page.
  NativeFileSenderGrantPage listFileSenderGrantsForWork(
    NativeFileSenderWork work, {
    NativeLinkEndpoint? after,
  }) {
    if (!supportsFileSenderGrantPages) {
      throw const GlobalSendNativeException(4);
    }
    return _runFileSenderWork(
      work,
      (center, store) => center._listWriteGrants(
        'gs_center_list_file_sender_grants',
        store: store,
        groupId: work._group,
        after: after,
        knownRevoked: _fileSenderRevocations(center, work._group),
      ),
    );
  }

  NativeBatchGrantState revokeFileSenderForWork(
    NativeFileSenderWork work, {
    required NativeLinkEndpoint sender,
    required NativeBatchGrantVersion expectedVersion,
  }) => _runFileSenderWork(
    work,
    (center, store) => center.revokeBatchWriteGrant(
      groupId: work._group,
      store: store,
      subject: sender,
      expectedVersion: expectedVersion,
      knownRevoked: _fileSenderRevocations(center, work._group),
    ),
  );

  T _runFileSenderWork<T>(
    NativeFileSenderWork work,
    T Function(NativeCenterClient, NativeBatchStore) run,
  ) {
    _requireFileSenderWork(this);
    // These isolate-local adapters never leave this function and never close
    // the borrowed handles. Native operation gates still serialize use.
    return run(
      NativeCenterClient._(_CenterApi(this), work._center),
      NativeBatchStore._(
        _BatchApi(_library),
        work._store,
        supportsProviderApply,
        _fileSenderInboxSpace,
      ),
    );
  }
}

void _requireFileSenderWork(GlobalSendNative core) {
  if (!core.supportsFileSenderWork) {
    throw const GlobalSendNativeException(4);
  }
}

void _ensureFileSenderSession(
  NativeCenterClient center,
  NativeIdentitySigner? signer,
) {
  if (!center.state().hasSession) {
    // Android's platform signer is invoked by Java on the same owner before
    // starting this Dart work. Do not fall back to an unverified roster.
    if (signer == null) throw const GlobalSendNativeException(14);
    center.refreshSigned(signer: signer, onlyIfDue: false);
  }
}

NativeKnownRevoked _fileSenderRevocations(
  NativeCenterClient center,
  String group,
) =>
    (peer) => center.peerDenied(
      group,
      peer.deviceId,
      peer.applicationId,
      peer.installationId,
    );
