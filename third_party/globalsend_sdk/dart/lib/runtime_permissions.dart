part of 'globalsend_runtime.dart';

typedef SdkFileSender = ({NativeLinkEndpoint endpoint, String name});
typedef SdkFileSenderPage = ({List<SdkFileSender> senders, String? nextAfter});

/// Management of the active file inbox. Authority remains in the native
/// grant store; roster data is only an authenticated way to choose a subject.
base class RuntimeFilePermissions {
  RuntimeFilePermissions({
    required NativeCenterClient center,
    required NativeBatchStore store,
    required String group,
    required String application,
    required String installation,
    required String library,
    required this.checkActive,
    Future<void> Function()? prepareOnline,
  }) : _scope = (
         work: center.createFileSenderWork(
           receivingStore: store,
           groupId: group,
         ),
         group: group,
         application: application,
         installation: installation,
         library: library,
       ),
       _prepareOnline = prepareOnline;

  final _SenderScope _scope;
  final void Function() checkActive;
  final Future<void> Function()? _prepareOnline;
  final _owner = RuntimeOwnerLane();
  bool _closed = false;

  void _requireOpen() {
    if (_closed) throw StateError('File permissions closed');
    checkActive();
  }

  Future<SdkFileSenderPage> list({String after = ''}) => _run((scope) async {
    await _prepareOnline?.call();
    _requireOpen();
    return _listSenders(scope, after, windowsSigner: _prepareOnline == null);
  });

  Future<NativeBatchGrantState?> grant(NativeLinkEndpoint sender) =>
      _run((scope) => _readGrant(scope, sender));

  Future<NativeFileSenderGrantPage> grants({NativeLinkEndpoint? after}) =>
      _run((scope) => _listGrants(scope, after));

  /// Call after the user approved this installation and expiry. Do not fetch
  /// another CAS version after confirmation; the version shown to the user wins.
  Future<NativeBatchGrantState> approve({
    required NativeLinkEndpoint sender,
    required int expiresAtMs,
    required NativeBatchGrantVersion expectedVersion,
  }) => _run((scope) async {
    await _prepareOnline?.call();
    _requireOpen();
    return _approve(
      scope,
      sender,
      expiresAtMs,
      expectedVersion,
      windowsSigner: _prepareOnline == null,
    );
  });

  Future<NativeBatchGrantState> revoke({
    required NativeLinkEndpoint sender,
    required NativeBatchGrantVersion expectedVersion,
  }) => _run((scope) => _revoke(scope, sender, expectedVersion));

  Future<T> _run<T>(Future<T> Function(_SenderScope) action) =>
      _owner.run(() async {
        _requireOpen();
        final result = await action(_scope);
        _requireOpen();
        return result;
      });

  Future<void> close() {
    _closed = true;
    return _owner.close();
  }
}

typedef _SenderScope = ({
  NativeFileSenderWork work,
  String group,
  String application,
  String installation,
  String library,
});

T _withSigner<T>(
  _SenderScope scope,
  T Function(GlobalSendNative, NativeIdentitySigner) action,
) {
  final sdk = GlobalSendNative.open(scope.library);
  final key = sdk.openKeyStoreIdentity(
    applicationId: scope.application,
    installationId: scope.installation,
  );
  try {
    return action(sdk, key.sign);
  } finally {
    key.close();
  }
}

Future<SdkFileSenderPage> _listSenders(
  _SenderScope scope,
  String after, {
  required bool windowsSigner,
}) => Isolate.run(() {
  final bytes = windowsSigner
      ? _withSigner(
          scope,
          (sdk, sign) => sdk.listFileSendersForWork(
            scope.work,
            signer: sign,
            after: after,
          ),
        )
      : GlobalSendNative.open(scope.library)
            .listFileSendersForWork(scope.work, after: after);
  final page = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
  if (page['groupId'] != scope.group) {
    throw StateError('应用名册与当前分组不符');
  }
  return (
    senders: [
      for (final row in page['installations'] as List)
        if (row['installationId'] != scope.installation)
          (
            endpoint: NativeLinkEndpoint(
              deviceId: row['deviceId'] as String,
              applicationId: row['applicationId'] as String,
              installationId: row['installationId'] as String,
            ),
            name: row['name'] as String,
          ),
    ],
    nextAfter: page['nextAfter'] as String?,
  );
});

Future<NativeBatchGrantState?> _readGrant(
  _SenderScope scope,
  NativeLinkEndpoint sender,
) => Isolate.run(
  () =>
      GlobalSendNative.open(scope.library)
          .getFileSenderGrantForWork(scope.work, sender: sender),
);

Future<NativeFileSenderGrantPage> _listGrants(
  _SenderScope scope,
  NativeLinkEndpoint? after,
) => Isolate.run(
  () =>
      GlobalSendNative.open(scope.library)
          .listFileSenderGrantsForWork(scope.work, after: after),
);

Future<NativeBatchGrantState> _approve(
  _SenderScope scope,
  NativeLinkEndpoint sender,
  int expiry,
  NativeBatchGrantVersion version, {
  required bool windowsSigner,
}) => Isolate.run(() {
  NativeBatchGrantState approve(
    GlobalSendNative sdk,
    NativeIdentitySigner? sign,
  ) => sdk.approveFileSenderForWork(
    scope.work,
    sender: sender,
    signer: sign,
    expiresAtMs: expiry,
    expectedVersion: version,
  );
  return windowsSigner
      ? _withSigner(scope, approve)
      : approve(GlobalSendNative.open(scope.library), null);
});

Future<NativeBatchGrantState> _revoke(
  _SenderScope scope,
  NativeLinkEndpoint sender,
  NativeBatchGrantVersion version,
) => Isolate.run(
  () => GlobalSendNative.open(scope.library).revokeFileSenderForWork(
    scope.work,
    sender: sender,
    expectedVersion: version,
  ),
);
