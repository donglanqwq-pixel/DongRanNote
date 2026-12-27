// Isolated ordinary-file recipient adapter, using only the public SDK API.
// It deliberately has no Note repository, UI, transport protocol, or queue.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:globalsend_native/globalsend_native.dart';

Uint8List _bytes(String value) => Uint8List.fromList(utf8.encode(value));
const _epoch = 'ordinary-inbox-v1';

Map<String, dynamic> _key(NativeBatchApplicationKey key) => {
  'applicationId': key.applicationId,
  'spaceId': key.spaceId,
  'replicaId': key.replicaId,
  'businessEpoch': key.businessEpoch,
  'sourceReplicaId': key.sourceReplicaId,
  'batchId': key.batchId,
  'digest': base64Encode(key.contentDigest),
};

NativeBatchBusinessReceipt? _lookup(
  String inbox,
  NativeBatchApplicationKey key,
) {
  final file = File('$inbox/${key.batchId}/receipt.json');
  if (!file.existsSync()) return null;
  final row = jsonDecode(file.readAsStringSync()) as Map;
  final expected = _key(key)..['businessEpoch'] = _epoch;
  for (final entry in expected.entries) {
    if (row[entry.key] != entry.value) {
      throw StateError('Original delivery changed: ${entry.key}');
    }
  }
  final full = NativeBatchApplicationKey(
    applicationId: key.applicationId,
    spaceId: key.spaceId,
    replicaId: key.replicaId,
    businessEpoch: _epoch,
    sourceReplicaId: key.sourceReplicaId,
    batchId: key.batchId,
    contentDigest: key.contentDigest,
  );
  return NativeBatchBusinessReceipt(key: full, receipt: _bytes('saved:v1'));
}

typedef _Read = ({
  (String, String)? received,
  NativeBatchDownloadWork? download,
});
_Read _serve(String dll, NativeBatchReceiveWork work, String inbox) {
  final core = GlobalSendNative.open(dll);
  (String, String)? received;
  NativeBatchDownloadWork? download;
  core.serveWindowsBatchWorkOnce(
    work,
    acceptTimeoutMs: 250,
    ioTimeoutMs: 5000,
    knownRevoked: (peer) => core.peerDeniedForCenterWork(
      centerId: work.centerId,
      groupId: work.groupId,
      peer: peer,
    ),
    onReceived: (source, batch) => received = (source, batch),
    lookupApplication: (key) => _lookup(inbox, key),
    onDownloadOffered: (job) => download = job,
    downloadConnectTimeoutMs: 5000,
    downloadHeaderTimeoutMs: 10000,
    downloadIdleTimeoutMs: 15000,
  );
  return (received: received, download: download);
}

void _download(
  String dll,
  NativeBatchDownloadWork job,
  int centerId,
  String group,
) {
  final core = GlobalSendNative.open(dll);
  core.runWindowsBatchDownloadWork(
    job,
    (peer) => core.peerDeniedForCenterWork(
      centerId: centerId,
      groupId: group,
      peer: peer,
    ),
  );
}

Future<_Read> _serveAsync(
  String dll,
  NativeBatchReceiveWork work,
  String inbox,
) => Isolate.run(() => _serve(dll, work, inbox));
Future<void> _downloadAsync(
  String dll,
  NativeBatchDownloadWork job,
  int centerId,
  String group,
) => Isolate.run(() => _download(dll, job, centerId, group));

Future<void> main(List<String> args) async {
  final config = jsonDecode(await File(args.single).readAsString()) as Map;
  String field(String key) => config[key] as String;
  final core = GlobalSendNative.open(field('dll'));
  final app = field('applicationId'), installation = field('installationId');
  if (config['cleanup'] == true) {
    try {
      final key = core.openKeyStoreIdentity(
        applicationId: app,
        installationId: installation,
      );
      try {
        key.delete();
      } finally {
        key.close();
      }
    } on GlobalSendNativeException catch (error) {
      if (error.callStatus != NativeCallStatus.noContent) rethrow;
    }
    return;
  }
  final root = field('root'), inbox = '$root/ordinary-received';
  await Directory(inbox).create(recursive: true);
  final now = DateTime.now().millisecondsSinceEpoch;
  final key = core.createKeyStoreIdentity(
    applicationId: app,
    installationId: installation,
    notBeforeMs: now - 60000,
    notAfterMs: now + 86400000,
  );
  NativeCenterClient? center;
  NativeBatchStore? store;
  NativeWindowsBatchListener? listener;
  Future<void>? listening;
  var stop = true;
  var errors = <String>[];
  final downloads = <Map<String, int>>[];
  final pending = <String, String>{};
  final durableReceived = <String, int>{};
  final savedResults = <String, Map<String, dynamic>>{};
  var saveOnReceive = false;
  void reply(Object value) => stdout.writeln(jsonEncode(value));
  try {
    center = core.openPersistentCenterClient(
      NativeCenterOptions(
        origin: field('origin'),
        prefix: '/gs',
        caPem: _bytes(field('caPem')),
        instanceId: field('instanceId'),
        issuerPublicKeyPem: _bytes(field('issuerPem')),
        applicationId: app,
        installationId: installation,
        certificatePem: _bytes(key.certificatePem),
      ),
      statePath: '$root/center-state.json',
    );
    const fixtureName = 'Independent SDK receiver';
    final authorization = center.beginApplicationAuthorization(
      name: fixtureName,
      platform: 'windows',
    );
    center.enrollSigned(
      name: fixtureName,
      platform: 'windows',
      enrollmentCode:
          authorization.poll() ??
          (throw StateError('Fixture did not approve PKCE')),
      signer: key.sign,
    );
    center.refreshSigned(signer: key.sign, onlyIfDue: false);
    String copy(NativeCenterField id) => utf8.decode(center!.copy(id)!);
    final device = copy(NativeCenterField.deviceId),
        group = copy(NativeCenterField.groupId);
    final options = NativeBatchOptions(
      databasePath: '$root/receiver.sqlite',
      privateAttachmentRoot: '$root/custody',
      applicationId: app,
      spaceId: nativeFileInboxSpace,
      replicaId: copy(NativeCenterField.replicaId),
      maxRecordBytes: 1048576,
      maxAttachmentBytes: 128 * 1024 * 1024,
    );
    await Directory('$root/custody').create(recursive: true);
    store = core.openBatchStore(options);
    listener = core.openWindowsBatchListener(bindAddress: field('bindIp'));
    Future<void> pause() async {
      stop = true;
      await listening;
      listening = null;
    }

    Map<String, dynamic> saveReceived(String id, {bool observe = false}) {
      final source = pending[id];
      if (source == null) throw StateError('Not durably received');
      final view = store!.prepareFiles(
        sourceReplicaId: source,
        requestId: id,
        businessEpoch: _epoch,
      )!;
      try {
        if (observe) {
          // Validate before both fresh writes and reads of an existing proof.
          for (var index = 0; index < view.attachmentCount; index++) {
            final name = view.fileEntry(index)!.displayName;
            if (name.isEmpty ||
                name == '.' ||
                name == '..' ||
                name.contains('/') ||
                name.contains('\\') ||
                name.contains(':')) {
              throw StateError('Unsafe observed filename');
            }
          }
        }
        int? renamedAtMs;
        final finalDir = Directory('$inbox/$id');
        if (!finalDir.existsSync()) {
          final stage = Directory('$inbox/.$id.writing')..createSync();
          final files = <Map<String, Object>>[];
          for (var index = 0; index < view.attachmentCount; index++) {
            final entry = view.fileEntry(index)!;
            if (entry.displayName.contains('/') ||
                entry.displayName.contains('\\')) {
              throw StateError('Unsafe filename');
            }
            final file = File('${stage.path}/${entry.displayName}')
                .openSync(mode: FileMode.write);
            try {
              view.copyFile(
                index,
                onChunk: (chunk) {
                  file.writeFromSync(chunk);
                  return true;
                },
              );
              file.flushSync();
            } finally {
              file.closeSync();
            }
            files.add({
              'name': entry.displayName,
              'bytes': entry.byteLength,
              'mediaType': entry.mediaType,
            });
          }
          File('${stage.path}/receipt.json').writeAsStringSync(
            jsonEncode({
              ..._key(view.key),
              'receipt': 'saved:v1',
              'files': files,
            }),
            flush: true,
          );
          stage.renameSync(finalDir.path);
          if (observe) renamedAtMs = DateTime.now().millisecondsSinceEpoch;
        }
        if (!observe) {
          return {
            'ok': true,
            'path': finalDir.path,
            'alreadyConfirmed': view.alreadyConfirmed,
          };
        }
        if (_lookup(inbox, view.key) == null) {
          throw StateError('Published directory lacks original proof');
        }
        final readBack = <Map<String, dynamic>>[];
        for (var index = 0; index < view.attachmentCount; index++) {
          final entry = view.fileEntry(index)!;
          final path = '${finalDir.path}/${entry.displayName}';
          final bytes = File(path).readAsBytesSync();
          if (bytes.length != entry.byteLength) {
            throw StateError('Saved length mismatch');
          }
          final file = <String, dynamic>{'path': path, 'bytes': bytes.length};
          if (entry.mediaType == 'image/png') {
            const signature = [137, 80, 78, 71, 13, 10, 26, 10];
            if (bytes.length < 24 ||
                List.generate(
                  8,
                  (i) => bytes[i] == signature[i],
                ).contains(false) ||
                ascii.decode(bytes.sublist(12, 16)) != 'IHDR') {
              throw StateError('Saved PNG header is invalid');
            }
            final header = ByteData.sublistView(bytes);
            file.addAll({
              'pngSignature': true,
              'width': header.getUint32(16),
              'height': header.getUint32(20),
            });
          }
          readBack.add(file);
        }
        // Deliberately exit before confirm: next listener recovers from
        // the atomically published original business proof, not a timer.
        return {
          'ok': true,
          'requestId': id,
          'durableReceivedAtMs': durableReceived[id],
          'renamedAtMs': renamedAtMs,
          'readBackAtMs': DateTime.now().millisecondsSinceEpoch,
          'files': readBack,
          'path': finalDir.path,
          'alreadyConfirmed': view.alreadyConfirmed,
        };
      } finally {
        view.release();
      }
    }

    Future<void> loop() async {
      final work = listener!.createReceiveWork(
        center: center!,
        store: store!,
        groupId: group,
      );
      while (!stop) {
        try {
          final read = await _serveAsync(field('dll'), work, inbox);
          if (read.download case final job?) {
            final timing = {'offered': DateTime.now().millisecondsSinceEpoch};
            downloads.add(timing);
            try {
              await _downloadAsync(field('dll'), job, work.centerId, group);
              timing['finished'] = DateTime.now().millisecondsSinceEpoch;
            } catch (_) {
              timing['failed'] = DateTime.now().millisecondsSinceEpoch;
              rethrow;
            } finally {
              core.closeWindowsBatchDownloadWork(job);
            }
          }
          if (read.received case final row?) pending[row.$2] = row.$1;
          // Download completion can persist RECEIVE without a second callback.
          final page = store!.recoveryInbound(
            throughSequence: store.metadataSequence,
            scanLimit: 256,
          );
          for (final row in page.entries) {
            pending[row.batchId] = row.sourceReplicaId;
            if (saveOnReceive) {
              durableReceived.putIfAbsent(
                row.batchId,
                () => DateTime.now().millisecondsSinceEpoch,
              );
            }
            if (saveOnReceive && !savedResults.containsKey(row.batchId)) {
              // No in-flight serve remains here. Stop before another accept so
              // proof cannot be confirmed until the explicit cold reopen.
              stop = true;
              savedResults[row.batchId] = saveReceived(
                row.batchId,
                observe: true,
              );
            }
          }
        } catch (error, stack) {
          errors.add('$error\n$stack');
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      }
    }

    reply({
      'ok': true,
      'deviceId': device,
      'groupId': group,
      'installationId': installation,
      'applicationId': app,
      'port': listener.port,
    });
    await for (final line
        in stdin.transform(utf8.decoder).transform(const LineSplitter())) {
      final command = jsonDecode(line) as Map;
      try {
        switch (command['op']) {
          case 'publish':
            center.publishDirectory(
              _bytes(
                jsonEncode({
                  'groupId': group,
                  'audience': [command['deviceId']],
                  'addresses': [
                    {
                      'ip': config['publishedIp'] ?? field('bindIp'),
                      'port': listener.port,
                    },
                  ],
                  'service': 'fileTransfer',
                  'capabilities': ['receiveFiles'],
                }),
              ),
            );
            reply({'ok': true});
          case 'approve':
            final sender = NativeLinkEndpoint(
              deviceId: command['deviceId'] as String,
              applicationId: command['applicationId'] as String,
              installationId: command['installationId'] as String,
            );
            final expiry = command['expiresAtMs'] as int;
            final grant = core.approveFileSenderForWork(
              center.createFileSenderWork(
                receivingStore: store!,
                groupId: group,
              ),
              sender: sender,
              signer: key.sign,
              expiresAtMs: expiry,
              expectedVersion: (generation: 0, revision: 0),
            );
            reply({'ok': true, 'revision': grant.version.revision});
          case 'start':
            if (listening != null) throw StateError('Already listening');
            saveOnReceive = command['saveOnReceive'] == true;
            stop = false;
            listening = loop();
            reply({'ok': true});
          case 'stop':
            await pause();
            reply({'ok': true});
          case 'status':
            reply({
              'ok': true,
              'pending': pending.keys.toList(),
              if (saveOnReceive) ...{
                'durableReceived': durableReceived,
                'savedResults': savedResults,
                'saveOnReceive': true,
              },
              'downloads': downloads,
              'errors': errors,
              'saved': Directory(inbox)
                  .listSync()
                  .whereType<Directory>()
                  .map((d) => d.path)
                  .toList(),
            });
          case 'save':
            await pause();
            final id = command['requestId'] as String;
            reply(saveReceived(id));
          case 'reopen':
            await pause();
            store!.close();
            store = core.openBatchStore(options);
            var recovered = 0;
            final through = store.metadataSequence;
            var after = 0;
            while (after < through) {
              final page = store.recoveryInbound(
                afterSequence: after,
                throughSequence: through,
                scanLimit: 256,
              );
              for (final row in page.entries) {
                final view = store.prepareFiles(
                  sourceReplicaId: row.sourceReplicaId,
                  requestId: row.batchId,
                  businessEpoch: _epoch,
                );
                if (view == null) continue;
                try {
                  final proof = _lookup(inbox, view.key);
                  if (proof != null) {
                    view.confirm(proof);
                    recovered++;
                  }
                } finally {
                  view.release();
                }
              }
              if (!page.hasMore) break;
              after = page.nextSequence;
            }
            reply({'ok': true, 'recoveredSavedProofs': recovered});
          case 'exit':
            await pause();
            reply({'ok': true});
            return;
          default:
            throw StateError('Unknown command');
        }
      } catch (error, stack) {
        reply({'ok': false, 'error': '$error', 'stack': '$stack'});
      }
    }
  } finally {
    stop = true;
    await listening;
    listener?.close();
    store?.close();
    center?.close();
    try {
      key.delete();
    } finally {
      key.close();
    }
  }
}
