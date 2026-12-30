import 'dart:convert';
import 'dart:ffi' show DynamicLibrary;
import 'dart:io';
import 'dart:typed_data';

import 'package:globalsend_native/runtime_objects.dart';

import '../data/library_repository.dart';

/// Note's durable business callbacks; transport and protocol belong to the SDK.
class NoteObjectSession {
  NoteObjectSession({
    required DynamicLibrary library,
    required this.repository,
    required Directory directory,
    required String instanceId,
    required String groupId,
    required String applicationId,
    required String spaceId,
    required String localDeviceId,
    required String localInstallationId,
    required String localReplicaId,
    required String peerDeviceId,
    required String peerInstallationId,
    required String peerReplicaId,
    required String libraryId,
  }) : _epoch = repository.restoreEpoch,
       _receiptScope = jsonEncode([
         libraryId,
         instanceId,
         groupId,
         applicationId,
         spaceId,
         localDeviceId,
         localInstallationId,
         localReplicaId,
         peerDeviceId,
         peerInstallationId,
         peerReplicaId,
       ]) {
    final libraryComponent = base64Url
        .encode(utf8.encode(libraryId))
        .replaceAll('=', '');
    if (libraryComponent.isEmpty) {
      throw ArgumentError.value(libraryId, 'libraryId');
    }
    session = RuntimeObjectSession(
      library: library,
      directory: Directory('${directory.path}/library-$libraryComponent'),
      instanceId: instanceId,
      groupId: groupId,
      applicationId: applicationId,
      spaceId: spaceId,
      localDeviceId: localDeviceId,
      localInstallationId: localInstallationId,
      localReplicaId: localReplicaId,
      peerDeviceId: peerDeviceId,
      peerInstallationId: peerInstallationId,
      peerReplicaId: peerReplicaId,
      inventory: _inventory,
      read: _read,
      apply: _apply,
      wasApplied: _wasApplied,
    );
  }

  final LibraryRepository repository;
  final int _epoch;
  final String _receiptScope;
  late final RuntimeObjectSession session;
  Set<String> get conflicts => session.conflicts;

  // The SDK orders turns. The repository serializes writes from all peers.
  // Check the generation without opening a new replica after a restore.
  void _checkLibrary() {
    if (repository.restoreEpoch != _epoch) {
      throw const StoreConflictException(message: '资料库已替换，请重新启用同步。');
    }
  }

  // The SDK freezes the entire dependency graph. All peers of this repository
  // can use the same projection until the committed inventory changes.
  static final _projections = Expando<RuntimeObjectInventory>();

  Future<RuntimeObjectInventory> _inventory() async {
    _checkLibrary();
    final inventory = await repository.exchangeInventory();
    _checkLibrary();
    return _projections[inventory] ??= RuntimeObjectInventory(
      versions: inventory.versions,
      dependencies: inventory.dependencies,
      descriptors: {
        for (final asset in inventory.assets.values)
          'asset/${asset.id}': asset.toJson(),
      },
      removed: inventory.removed,
      groups: {
        for (final key in inventory.versions.keys.followedBy(inventory.removed))
          key: key.startsWith('page/') ? 'notebook/${key.split('/')[1]}' : key,
      },
    );
  }

  Future<Uint8List> _read(String key, String expectedVersion) async {
    _checkLibrary();
    final bytes = await repository.readExchangeObject(key, expectedVersion);
    _checkLibrary();
    return bytes;
  }

  Future<Set<String>> _apply(RuntimeObjectTransaction transaction) async {
    _checkLibrary();
    final unsupported = transaction.removed.keys
        .where((key) => !RegExp(r'^page/[^/]+/[^/]+$').hasMatch(key))
        .toSet();
    if (unsupported.isNotEmpty) {
      return unsupported;
    }
    final media = <String, AssetRecord>{};
    for (final entry in transaction.descriptors.entries) {
      if (!entry.key.startsWith('asset/')) continue;
      final asset = AssetRecord.fromJson(entry.value);
      if (entry.key != 'asset/${asset.id}') {
        throw const FormatException('素材描述与对象标识不匹配');
      }
      media[asset.id] = asset;
    }
    final local = await repository.exchangeInventory();
    _checkLibrary();
    return repository.applyExchange(
      local: local,
      changes: transaction.changes,
      expectedVersions: transaction.expectedVersions,
      media: media,
      removedPages: transaction.removed,
      receipt: (scope: _receiptScope, id: transaction.id),
    );
  }

  Future<bool> _wasApplied(String transactionId) async {
    _checkLibrary();
    final receipt = await repository.exchangeReceipt(_receiptScope);
    _checkLibrary();
    return receipt == transactionId;
  }
}
