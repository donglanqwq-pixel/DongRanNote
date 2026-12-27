part of 'globalsend_runtime.dart';

/// Identity supplied by the authenticated SDK application, not by file names.
typedef SdkFileDelivery = ({
  String receiverScope,
  String sourceReplicaId,
  String requestId,
  String contentDigest,
});

typedef SdkInboxFile = ({String fileId, String name, int size, String sha256});

/// Pure data for a network worker: no paths, file handles, executor or SDK.
final class SdkFileReceiptSnapshot {
  SdkFileReceiptSnapshot._(Map<String, Object?> rows)
    : _proofs = Map.unmodifiable(
        rows.map((key, value) {
          final row = value as Map;
          return MapEntry(key, (
            digest: row['digest'] as String,
            proof: row['receipt'] as String?,
          ));
        }),
      );

  final Map<String, ({String digest, String? proof})> _proofs;

  Uint8List? lookup(SdkFileDelivery delivery) {
    final row = _proofs[RuntimeFileInbox._key(delivery)];
    if (row == null) return null;
    if (row.digest != delivery.contentDigest) {
      throw StateError('原文件任务的内容身份已改变');
    }
    final proof = row.proof;
    return proof == null ? null : base64Decode(proof).asUnmodifiableView();
  }

  /// Only the current receiver's immutable proofs cross the private Android
  /// engine channel, once when the relay is configured.
  Map<String, Map<String, Map<String, Object>>> relayProofs(String scope) {
    final result = <String, Map<String, Map<String, Object>>>{};
    for (final proof in _proofs.entries) {
      final receipt = proof.value.proof;
      if (receipt == null) continue;
      final key = (jsonDecode(proof.key) as List).cast<String>();
      if (key[0] != scope) continue;
      (result[key[1]] ??= {})[key[2]] = {
        'digest': proof.value.digest,
        'receipt': base64Decode(receipt),
      };
    }
    return result;
  }
}

/// Persists only local save dispositions. The SDK still owns the incoming
/// queue, authentication, network retry and attachment custody.
final class RuntimeFileInbox {
  RuntimeFileInbox(this._state);

  final File _state;
  Future<void> _tail = Future.value();

  static final _savedReceipt = Uint8List.fromList(utf8.encode('saved:v1'))
      .asUnmodifiableView();

  static String _key(SdkFileDelivery delivery) => jsonEncode([
    delivery.receiverScope,
    delivery.sourceReplicaId,
    delivery.requestId,
  ]);

  Future<T> _serial<T>(Future<T> Function() action) {
    final next = _tail.then((_) => action());
    _tail = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  Future<Map<String, Object?>> _load() async => await _state.exists()
      ? Map<String, Object?>.from(
          jsonDecode(await _state.readAsString()) as Map,
        )
      : <String, Object?>{};

  Future<void> _save(Map<String, Object?> rows) async {
    final temporary = File('${_state.path}.tmp');
    await temporary.writeAsString(jsonEncode(rows), flush: true);
    await temporary.rename(_state.path);
  }

  static Map<String, Object?>? _readDelivery(
    Map<String, Object?> rows,
    SdkFileDelivery delivery,
  ) {
    final record = rows[_key(delivery)];
    if (record == null) return null;
    final row = Map<String, Object?>.from(record as Map);
    if (row['digest'] != delivery.contentDigest) {
      throw StateError('原文件任务的内容身份已改变');
    }
    return row;
  }

  Future<Uint8List?> lookup(SdkFileDelivery delivery) => _serial(() async {
    final row = _readDelivery(await _load(), delivery);
    return _receipt(row);
  });

  /// Load before entering an SDK listener. Its synchronous callbacks must not
  /// reenter the journal or wait for the Dart storage executor.
  Future<SdkFileReceiptSnapshot> snapshotReceipts() =>
      _serial(() async => SdkFileReceiptSnapshot._(await _load()));

  static Uint8List? _receipt(Map<String, Object?>? row) {
    final stored = row?['receipt'] as String?;
    return stored == null ? null : base64Decode(stored).asUnmodifiableView();
  }

  /// Allocate a unique, owned location or resume the given original allocation.
  /// [commit] durably registers the verified location under a stable item ID;
  /// implementations must tolerate replay after a lost response. [close] does
  /// not publish. The resulting proof survives deletion by the user.
  Future<Uint8List> save<T>({
    required SdkFileDelivery delivery,
    required List<SdkInboxFile> files,
    required Future<T> Function(SdkInboxFile, String? previous, bool committing)
    open,
    required String Function(T) locationOf,
    required Future<bool> Function(SdkInboxFile, T) verify,
    required Future<void> Function(int, T) copy,
    required Future<void> Function(T) close,
    required Future<void> Function(SdkInboxFile, T, String transferId) commit,
    required void Function() checkActive,
  }) => _serial(() async {
    checkActive();
    if (files.isEmpty ||
        files.map((file) => file.fileId).toSet().length != files.length) {
      throw const FormatException('文件清单为空或包含重复文件');
    }
    final rows = await _load();
    final key = _key(delivery);
    final previous = _readDelivery(rows, delivery);
    final receipt = _receipt(previous);
    if (receipt != null) return receipt;
    final row = previous ?? {'digest': delivery.contentDigest};
    final locations = Map<String, String>.from(row['locations'] as Map? ?? {});
    final registered = Set<String>.from(row['registered'] as List? ?? []);
    rows[key] = row;
    row['locations'] = locations;
    final transfer = 'sdk-file:${base64Url.encode(utf8.encode(key))}';

    for (var i = 0; i < files.length; i++) {
      checkActive();
      final item = files[i];
      if (registered.contains(item.fileId)) continue;

      final previousLocation = locations[item.fileId];
      final committing = row['committing'] == item.fileId;
      final target = await open(item, previousLocation, committing);
      try {
        checkActive();
        final location = locationOf(target);
        if (location.isEmpty ||
            locations.entries.any(
              (e) => e.key != item.fileId && e.value == location,
            )) {
          throw StateError('File destination is missing or already allocated');
        }
        if (committing &&
            (previousLocation != location || !await verify(item, target))) {
          throw const GlobalSendNativeException(20);
        }
        if (previousLocation != location) {
          locations[item.fileId] = location;
          await _save(rows);
        }
        if (!committing &&
            (location != previousLocation || !await verify(item, target))) {
          checkActive();
          await copy(i, target);
          if (!await verify(item, target))
            throw const FormatException('接收文件完整性校验失败');
        }
      } finally {
        await close(target);
      }
      checkActive();
      if (!committing) {
        // After this marker, a restart must not rewrite a user-visible file
        // merely because the acknowledgement of registration was lost.
        row['committing'] = item.fileId;
        await _save(rows);
      }
      checkActive();
      await commit(item, target, transfer);
      row.remove('committing');
      registered.add(item.fileId);
      row['registered'] = registered.toList();
      await _save(rows);
    }
    checkActive();
    // Keep the original proof, not destination paths or draft allocations.
    rows[key] = {
      'digest': delivery.contentDigest,
      'receipt': base64Encode(_savedReceipt),
    };
    await _save(rows);
    return _savedReceipt;
  });
}

typedef SdkFileReceiveScope = ({
  String instanceId,
  String groupId,
  String deviceId,
  String applicationId,
  String installationId,
  String replicaId,
  String epoch,
});

/// Apply an authenticated, durably received SDK ordinary file batch on the
/// host's storage executor. The host retains its store and owns network jobs.
final class RuntimeFileReceiver {
  RuntimeFileReceiver({
    required this.packagedLibraryPath,
    required this.inbox,
    required this.scope,
  });

  static const spaceId = nativeFileInboxSpace;
  final String packagedLibraryPath;
  final RuntimeFileInbox inbox;
  final SdkFileReceiveScope scope;

  void _requireStore(NativeBatchStore store) {
    final owner = store.owner;
    if (owner == null ||
        owner.applicationId != scope.applicationId ||
        owner.replicaId != scope.replicaId ||
        owner.spaceId != spaceId ||
        [
          scope.instanceId,
          scope.groupId,
          scope.deviceId,
          scope.installationId,
          scope.epoch,
        ].any((id) => id.isEmpty)) {
      throw ArgumentError('File receiver and store scope differ');
    }
  }

  static String receiptScope(SdkFileReceiveScope scope) => jsonEncode([
    scope.instanceId,
    scope.groupId,
    scope.deviceId,
    scope.applicationId,
    scope.installationId,
    spaceId,
    scope.replicaId,
    scope.epoch,
  ]);

  static SdkFileDelivery? _delivery(
    NativeBatchApplicationKey key,
    SdkFileReceiveScope scope,
  ) {
    if (key.applicationId != scope.applicationId ||
        key.spaceId != spaceId ||
        key.replicaId != scope.replicaId ||
        key.businessEpoch != scope.epoch) {
      return null;
    }
    return (
      receiverScope: receiptScope(scope),
      sourceReplicaId: key.sourceReplicaId,
      requestId: key.batchId,
      contentDigest: base64Encode(key.contentDigest),
    );
  }

  Future<SdkFileReceiptSnapshot> snapshotReceipts() => inbox.snapshotReceipts();

  /// A private application directory, never a sender-controlled path.
  /// The business index records [item.name] separately and deduplicates
  /// registration by transfer ID + file ID. No user files are replaced.
  Future<NativeBatchBusinessReceipt?> savePrivate({
    required NativeBatchStore store,
    required String sourceReplicaId,
    required String requestId,
    required Directory directory,
    required void Function(NativeInboundBatchSource) requireAuthorized,
    required Future<void> Function(
      SdkInboxFile item,
      File file,
      String transferId,
    )
    register,
  }) => apply(
    store: store,
    sourceReplicaId: sourceReplicaId,
    requestId: requestId,
    requireAuthorized: requireAuthorized,
    save: (delivery, source, files, copy, checkActive) async {
      final root = await directory.resolveSymbolicLinks();
      final indices = {
        for (var i = 0; i < files.length; i++) files[i].fileId: i,
      };
      await inbox.save<File>(
        delivery: delivery,
        files: files,
        open: (item, previous, committing) async {
          if (previous != null) {
            final original = File(previous);
            if (original.parent.parent.path != root ||
                original.uri.pathSegments.last != 'body' ||
                !original.parent.uri.pathSegments
                    .where((s) => s.isNotEmpty)
                    .last
                    .startsWith('gs-') ||
                await FileSystemEntity.type(previous, followLinks: false) !=
                    FileSystemEntityType.file ||
                await original.parent.resolveSymbolicLinks() !=
                    original.parent.path) {
              throw const GlobalSendNativeException(20);
            }
            return original;
          }
          if (committing) throw const GlobalSendNativeException(20);
          final folder = await Directory(root).createTemp('gs-');
          return File('${folder.path}/body').create(exclusive: true);
        },
        locationOf: (file) => file.path,
        close: (_) async {},
        verify: (item, file) => copy.matches(indices[item.fileId]!, file.path),
        copy: (i, file) => copy(i, file.path),
        commit: register,
        checkActive: checkActive,
      );
    },
  );

  /// Construct the callback on the listener's isolate from its data snapshot.
  /// [onMissing] may collect IDs only. Submit them after the native exchange
  /// returns; this callback cannot reenter the original store.
  static NativeBatchApplicationLookup lookupFor(
    SdkFileReceiveScope current,
    SdkFileReceiptSnapshot receipts, {
    void Function(String sourceReplicaId, String batchId)? onMissing,
  }) => (requested) {
    final key = requested.businessEpoch.isEmpty
        ? NativeBatchApplicationKey(
            applicationId: requested.applicationId,
            spaceId: requested.spaceId,
            replicaId: requested.replicaId,
            businessEpoch: current.epoch,
            sourceReplicaId: requested.sourceReplicaId,
            batchId: requested.batchId,
            contentDigest: requested.contentDigest,
          )
        : requested;
    final delivery = _delivery(key, current);
    if (delivery == null) return null;
    final bytes = receipts.lookup(delivery);
    if (bytes == null) onMissing?.call(key.sourceReplicaId, key.batchId);
    return bytes == null
        ? null
        : NativeBatchBusinessReceipt(key: key, receipt: bytes);
  };

  /// Recover already received batches after the host restarts without relying
  /// on the sender retrying. Run before starting the live application loop.
  Future<({int recovered, int deferred})> recoverPending({
    required NativeBatchStore store,
    required Future<NativeBatchBusinessReceipt?> Function(String, String) apply,
    required void Function() checkActive,
    required void Function(NativeInboundRecoveryEntry, Object, StackTrace)
    onDeferred,
    required int scanLimit,
  }) async {
    checkActive();
    _requireStore(store);
    final through = store.metadataSequence;
    var after = 0, recovered = 0, deferred = 0;
    if (through == 0) return (recovered: recovered, deferred: deferred);
    final snapshot = await snapshotReceipts();
    final lookup = lookupFor(scope, snapshot);
    while (after < through) {
      checkActive();
      final page = store.recoveryInbound(
        afterSequence: after,
        throughSequence: through,
        scanLimit: scanLimit,
      );
      for (final row in page.entries) {
        checkActive();
        try {
          // prepareFiles creates a durable intent. A denied first delivery
          // must not win a race against the sender's cancellation.
          final savedKey = jsonEncode([
            receiptScope(scope),
            row.sourceReplicaId,
            row.batchId,
          ]);
          if (snapshot._proofs[savedKey]?.proof != null) {
            final view = store.prepareFiles(
              sourceReplicaId: row.sourceReplicaId,
              requestId: row.batchId,
              businessEpoch: scope.epoch,
            );
            if (view == null) {
              throw StateError('待恢复的文件任务缺少收件记录');
            }
            try {
              if (view.alreadyConfirmed) {
                final saved = lookup(view.key);
                if (saved == null) {
                  throw StateError('已确认的文件任务缺少保存回执');
                }
                view.confirm(saved);
                continue;
              }
            } finally {
              view.release();
            }
          }
          if (await apply(row.sourceReplicaId, row.batchId) == null) {
            throw StateError('待恢复的文件任务缺少已认证来源');
          }
          recovered++;
        } catch (error, stack) {
          checkActive();
          deferred++;
          onDeferred(row, error, stack);
        }
      }
      if (!page.hasMore) break;
      if (page.nextSequence <= after || page.nextSequence > through) {
        throw StateError('Invalid inbound recovery cursor');
      }
      after = page.nextSequence;
      // Let the application event loop run even for pages without work.
      await Future<void>.delayed(Duration.zero);
    }
    return (recovered: recovered, deferred: deferred);
  }

  Future<NativeBatchBusinessReceipt?> apply({
    required NativeBatchStore store,
    required String sourceReplicaId,
    required String requestId,

    required void Function(NativeInboundBatchSource source) requireAuthorized,
    required Future<void> Function(
      SdkFileDelivery delivery,
      NativeInboundBatchSource source,
      List<SdkInboxFile> files,
      RuntimeFileBytes copy,
      void Function() checkActive,
    )
    save,
  }) async {
    _requireStore(store);
    final source = store.inboundSource(
      sourceReplicaId: sourceReplicaId,
      batchId: requestId,
    );
    if (source == null) return null;
    if (source.instanceId != scope.instanceId ||
        source.groupId != scope.groupId ||
        source.replicaId != sourceReplicaId ||
        source.batchId != requestId) {
      throw StateError('文件收件来源与当前中心或空间不符');
    }
    void checkActive() => requireAuthorized(source);
    checkActive();
    final application = store.prepareFiles(
      sourceReplicaId: sourceReplicaId,
      requestId: requestId,
      businessEpoch: scope.epoch,
    );
    if (application == null) return null;
    try {
      final key = application.key;
      final delivery = _delivery(key, scope);
      if (delivery == null ||
          key.batchId != requestId ||
          key.sourceReplicaId != sourceReplicaId) {
        throw StateError('文件任务与当前接收身份不符');
      }
      var bytes = await inbox.lookup(delivery);
      if (bytes == null) {
        if (application.alreadyConfirmed) {
          throw StateError('已确认的文件任务缺少保存回执，需先恢复原记录');
        }
        final files = <SdkInboxFile>[];
        for (var index = 0; index < application.attachmentCount; ++index) {
          final file = application.fileEntry(index);
          if (file == null) throw StateError('已接收文件与文件清单不符');
          files.add((
            fileId: file.fileId,
            name: file.displayName,
            size: file.byteLength,
            sha256: file.sha256,
          ));
        }

        checkActive();
        await save(
          delivery,
          source,
          List.unmodifiable(files),
          RuntimeFileBytes._(packagedLibraryPath, application, checkActive),
          checkActive,
        );
        bytes = await inbox.lookup(delivery);
        if (bytes == null) throw StateError('未能读回已保存的文件回执');
      }
      checkActive();
      final receipt = NativeBatchBusinessReceipt(key: key, receipt: bytes);
      application.confirm(receipt);
      return receipt;
    } finally {
      application.release();
    }
  }
}

/// Borrowed for the duration of save. Await each operation before returning.
final class RuntimeFileBytes {
  RuntimeFileBytes._(this._library, this._application, this._check);
  final String _library;
  final NativeBatchApplication _application;
  final void Function() _check;
  Future<void> call(int index, String path) {
    _check();
    return _copyOnWorker(
      _library,
      _application.createFileCopyWork(index),
      path,
    );
  }

  Future<bool> matches(int index, String path) {
    _check();
    return _verifyOnWorker(
      _library,
      _application.createFileCopyWork(index),
      path,
    );
  }
}

Future<void> _copyOnWorker(
  String library,
  NativeFileCopyWork work,
  String path,
) => Isolate.run(() => _writeWork(library, work, path));

Future<bool> _verifyOnWorker(
  String library,
  NativeFileCopyWork work,
  String path,
) => Isolate.run(() {
  final core = library.isEmpty
      ? GlobalSendNative.linked()
      : GlobalSendNative.open(library);
  final file = File(path).openSync();
  try {
    var matches = true;
    core.copyFileWork(
      work,
      onChunk: (bytes) {
        if (matches) matches = _equalBytes(bytes, file.readSync(bytes.length));
        return true;
      },
    );
    return matches && file.readByteSync() == -1;
  } finally {
    file.closeSync();
  }
});

void _writeWork(String library, NativeFileCopyWork work, String path) {
  final core = library.isEmpty
      ? GlobalSendNative.linked()
      : GlobalSendNative.open(library);
  final destination = File(path).openSync(mode: FileMode.write);
  try {
    core.copyFileWork(
      work,
      onChunk: (bytes) {
        destination.writeFromSync(bytes);
        return true;
      },
    );
    destination.flushSync();
  } finally {
    destination.closeSync();
  }
}

Future<int?> publishSdkFileDirectory({
  required String library,
  required NativeCenterRefreshWork work,
  required String group,
  required String address,
  required int port,
  required List<String> audience,
}) => Isolate.run(
  () =>
      (library.isEmpty
              ? GlobalSendNative.linked()
              : GlobalSendNative.open(library))
          .updateFileDirectoryForCenterWork(
            work,
            groupId: group,
            address: address,
            port: port,
            audience: audience,
          ),
);

/// Traverse verified pages and reject cyclic cursors, not just repeats.
List<NativeLinkEndpoint> runtimeFileRecipients(
  NativeFileRecipientPage? Function(String? after) page,
) {
  final cursors = <String>{};
  final targets = <NativeLinkEndpoint>[];
  String? after;
  do {
    final result = page(after);
    if (result == null) break;
    targets.addAll(result.recipients);
    after = result.nextAfter;
    if (after != null && (after.isEmpty || !cursors.add(after))) {
      throw const GlobalSendNativeException(18);
    }
  } while (after != null);
  return targets;
}
