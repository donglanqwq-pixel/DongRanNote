part of 'note_sync_runtime_windows.dart';

Future<Map> _pollWindowsRelay(
  String dll,
  NativeDispatchWork work,
  String group,
  String after,
  String epoch,
  Map<(String, String), NativeBatchBusinessReceipt> proofs,
) => Isolate.run(() {
  final core = loadNoteSyncSdk(packagedLibraryPath: dll);
  return readNoteRelayPage(
    epoch: epoch,
    proofs: proofs,
    poll: (received, lookup) => core.pollWindowsRelayFilesWork(
      work,
      groupId: group,
      after: after,
      knownRevoked: (peer) => _workDenied(core, work.centerId, group, peer),
      onReceived: received,
      lookupApplication: lookup,
    ),
  );
});

/// One poll per SDK cursor on the original library store. Never hold the UI
/// executor or a transport admission pause across a center round trip.
class _RelayInbox {
  _RelayInbox(this.owner)
    : work = owner.store.createDispatchWork(center: owner.identity.center);
  final _Session owner;
  final NativeDispatchWork work;
  final proofs = <(String, String), NativeBatchBusinessReceipt>{};
  String after = '';
  Timer? _timer;
  Future<void>? _active;
  Future<Map>? _network;
  Future<void> yieldCenter() async {
    try {
      await _network;
    } catch (_) {
      // The poll handles transport failures. The center is free again.
    }
  }

  bool _restarting = false;
  void restart() {
    _timer?.cancel();
    _timer = null;
    after = '';
    _restarting = _active != null;
    schedule();
  }

  bool get allowed => owner.androidTransport?.mobile.allowRelayPoll ?? true;

  // Apple's signed poll belongs to the SDK actor, which owns both the
  // original center and its synchronous signer. Neither runs on the UI isolate.
  Future<Map> _pollNative(String epoch) async {
    if (!Platform.isIOS) {
      return _pollWindowsRelay(
        owner.dll,
        work,
        owner.group,
        after,
        epoch,
        proofs,
      );
    }
    return readNoteRelayPage(
      epoch: epoch,
      proofs: proofs,
      poll: (received, lookup) => owner.identity.center.pollSignedRelayFiles(
        store: owner.store,
        groupId: owner.group,
        after: after,
        signer: owner.identity.keyStore!.sign,
        knownRevoked: (peer) =>
            _workDenied(owner.core, work.centerId, owner.group, peer),
        onReceived: received,
        lookupApplication: lookup,
      ),
    );
  }

  void schedule([int delay = 0]) {
    if (!allowed) return;
    if (owner.closing ||
        owner.draining ||
        owner.executionPaused ||
        _active != null ||
        _timer != null) {
      return;
    }
    _timer = Timer(Duration(milliseconds: delay), () {
      _timer = null;
      if (owner.closing || owner.draining || owner.executionPaused || !allowed) return;
      final mobile = owner.androidTransport?.mobile;
      final round = mobile?.round;
      var next = 5000;
      _active = _poll()
          .then<void>(
            (ms) {
              next = ms;
            },
            onError: (Object error, StackTrace stack) {
              // A disconnected center does not disable local discovery or listeners.
              if (error is GlobalSendNativeException &&
                  error.callStatus == NativeCallStatus.busy) {
                next = 250;
              } else if (mobile != null) {
                mobile.finishPage(round!, hasMore: false, needsProof: false);
              }
            },
          )
          .whenComplete(() {
            _active = null;
            if (_restarting) {
              _restarting = false;
              schedule();
            } else if (next >= 0) {
              schedule(next);
            }
          });
    });
  }

  Future<int> _poll() async {
    final bridge = owner.androidTransport;
    final mobile = bridge?.mobile;
    final round = mobile?.round;
    if (mobile != null &&
        await owner.networkPolicy() != mobile.permittedNetwork) {
      // Mode changes are serialized with the dispatcher by checkAddresses.
      return 500;
    }
    if (bridge != null && !await bridge.prepareReceiveWindow(work)) return 100;
    final pin = await owner.client.acquireEpochPin();
    late final Map page;
    try {
      if (owner.closing || owner.executionPaused) return 0;
      if (owner.managing ||
          !allowed ||
          round != mobile?.round ||
          bridge?.windowReady == false) {
        return 250;
      }
      proofs.removeWhere((_, proof) => proof.key.businessEpoch != pin.epoch);
      _network = bridge == null
          ? _pollNative(pin.epoch)
          : bridge.pollRelay(work, owner.group, after, pin.epoch, [
              for (final proof in proofs.values)
                {
                  'key': androidSyncCommitKey(noteSyncCommitKey(proof.key)),
                  'receipt': proof.receipt,
                },
            ]);
      page = await _network!;
    } finally {
      _network = null;
      await pin.release();
    }
    if (round == mobile?.round) after = page['nextAfter'] as String;
    final delay = page['retryAfterMs'] as int;
    if (owner.closing) return delay;
    (String, String) id(dynamic row) =>
        (row['sourceReplicaId'] as String, row['batchId'] as String);
    final transferStatus = page['transferStatus'] as int;
    mobile?.gotPage(
      round!,
      hasMore: after.isNotEmpty,
      transferStatus: transferStatus,
    );
    if (transferStatus == NativeCallStatus.ok.index) {
      for (final row in page['used'] as List) {
        proofs.remove(id(row));
      }
    }
    final pending = {
      for (final row in page['received'] as List) id(row),
      for (final row in page['lookups'] as List) id(row),
    };
    if (pending.isEmpty) {
      mobile?.finishPage(
        round!,
        hasMore: after.isNotEmpty,
        needsProof: proofs.isNotEmpty,
      );
      return delay;
    }
    final receiver = NoteSyncWindowsReceiver(
      sdk: owner.core,
      store: owner.store,
      center: owner.identity.center,
      androidTransport: bridge,
      groupId: owner.group,
      catalogId: _catalog,
      client: owner.client,
      onApplying: owner.startApplying,
      onVerified: owner.sourceVersions.remember,
    );
    for (final (source, batch) in pending) {
      if (owner.closing) break;
      try {
        // Same lookup, atomic applyOnce, holds, and confirmation as direct
        // RECEIVE. This is also how a missing proof is restored after restart.
        final receipt = await receiver.apply(source, batch);
        if (receipt != null) proofs[(source, batch)] = receipt;
        owner.observeInbound(
          'relay',
          NoteSyncInboundResult(source, batch, receipt, null),
        );
      } catch (error) {
        owner.observeInbound(
          'relay',
          NoteSyncInboundResult(source, batch, null, error),
        );
      }
    }
    mobile?.finishPage(
      round!,
      hasMore: after.isNotEmpty,
      needsProof: proofs.isNotEmpty,
    );
    return delay;
  }

  Future<void> pause() async {
    _timer?.cancel();
    _timer = null;
    await _active;
  }

  Future<void> close() async {
    _timer?.cancel();
    if (_active != null) {
      final bridge = owner.androidTransport;
      if (bridge != null) {
        await bridge.stopRelay(work, owner.group);
      } else if (Platform.isIOS) {
        owner.identity.center.stopRelayFilePolls(owner.store);
      } else {
        owner.core.stopWindowsRelayFilesWork(work);
      }
      await _active;
    }
    proofs.clear();
  }
}
