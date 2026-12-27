// Windows acceptance entry point. It renders the real Note application and
// uses its one repository/business executor. Only the control channel is a
// fixture; transport, custody, authentication and retry are the packaged SDK.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/main.dart' show NotesApp;
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/data/note_sync_projection.dart';
import 'package:lightweight_notes/data/note_sync_editor_guard.dart';
import 'package:lightweight_notes/platform/storage_io.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';
import 'package:lightweight_notes/platform/note_sync_business.dart';
import 'package:lightweight_notes/platform/note_sync_business_port.dart';
import 'package:lightweight_notes/platform/note_sync_dispatch_wakeup.dart';
import 'package:lightweight_notes/platform/note_sync_windows_receiver.dart';
import 'package:lightweight_notes/platform/note_sync_outbox.dart';
import 'package:lightweight_notes/platform/note_sync_keystore_identity.dart';
import 'package:lightweight_notes/platform/note_sync_receiver_execution.dart';
import 'package:lightweight_notes/platform/idle_library_maintenance.dart';
import 'package:lightweight_notes/ui/note_binding.dart';

const _fixtureApp = 'com.donglan.dongrannote.sync_fixture';
const _space = 'library';
const _catalog = 'library-conflicts';
const _ioTimeout = 5000;

class _FixtureBusiness extends NoteSyncBusiness {
  _FixtureBusiness({
    required super.repository,
    required super.sdk,
    required super.replicaId,
    required super.applicationId,
    required super.spaceId,
  });
  bool deferNextApply = false;
  @override
  Future<void> apply(NoteSyncIncomingBatch batch) {
    if (deferNextApply) {
      deferNextApply = false;
      throw const NoteSyncEditorBusyException();
    }
    return super.apply(batch);
  }
}

Future<void> _jsonFile(String path, Object value) async {
  final staged = File('$path.writing');
  await staged.writeAsString(jsonEncode(value), flush: true);
  await staged.rename(path);
}

class _SdkClient {
  _SdkClient() {
    _subscription = _responses.listen((dynamic raw) {
      final row = raw as Map;
      if (row.containsKey('ready')) {
        _ready.complete(Map<String, dynamic>.from(row['ready'] as Map));
        return;
      }
      if (row.containsKey('startupError')) {
        _ready.completeError(StateError(row['startupError'] as String));
        return;
      }
      final pending = _pending.remove(row['id']);
      if (row['ok'] == true) {
        pending?.complete(row['value']);
      } else {
        pending?.completeError(StateError(row['error'] as String));
      }
    });
  }
  final _responses = ReceivePort(), _exit = ReceivePort();
  late final StreamSubscription<dynamic> _subscription;
  final _ready = Completer<Map<String, dynamic>>();
  final _pending = <int, Completer<dynamic>>{};
  late SendPort _requests;
  var _next = 0;
  Future<Map<String, dynamic>> open(Map<String, dynamic> config) async {
    await Isolate.spawn(_sdkWorker, (
      _responses.sendPort,
      config,
    ), onExit: _exit.sendPort);
    final ready = await _ready.future;
    _requests = ready.remove('requests') as SendPort;
    return ready;
  }

  Future<dynamic> call(String op, [Object? args]) {
    final id = ++_next, done = Completer<dynamic>();
    _pending[id] = done;
    _requests.send({'id': id, 'op': op, 'args': args});
    return done.future;
  }

  Future<void> close() async {
    await call('close');
    await _exit.first;
    await _subscription.cancel();
    _responses.close();
    _exit.close();
  }
}

Future<void> main(List<String> args) async {
  final binding = NoteWidgetsBinding();
  if (!Platform.isWindows || args.length != 1) {
    throw StateError('Windows fixture requires one isolated configuration');
  }
  final config = jsonDecode(
    await File(args.single).readAsString(),
  ) as Map<String, dynamic>;
  if (config['applicationId'] != _fixtureApp) {
    throw StateError('Only disposable fixture identities are accepted');
  }
  final allowed = (await Directory(
    'build/verification/note-sync-windows',
  ).resolveSymbolicLinks()).toLowerCase();
  for (final key in ['dataRoot', 'sdkRoot', 'controlRoot']) {
    final actual = (await Directory(
      config[key] as String,
    ).resolveSymbolicLinks()).toLowerCase();
    if (!actual.startsWith('$allowed${Platform.pathSeparator}')) {
      throw StateError('Fixture path outside owned run directory');
    }
  }
  final control = config['controlRoot'] as String;
  final sdkClient = _SdkClient();
  LibraryRepository? repo;
  NoteSyncBusinessPort? bridge;
  try {
    final identity = await sdkClient.open(config);
    repo = await LibraryRepository.openCatalog(
      store: await PageBlockStore.open(
        await FileKeyValueStore.open(Directory(config['dataRoot'] as String)),
        snapshots: AutomaticSnapshotPolicy.standard,
      ),
    );
    final repository = repo;
    final business = _FixtureBusiness(
      repository: repository,
      sdk: loadNoteSyncSdk(),
      replicaId: identity['replicaId'] as String,
      applicationId: _fixtureApp,
      spaceId: _space,
    );
    bridge = NoteSyncBusinessPort(business);
    await sdkClient.call('attach', bridge.sendPort);
    runApp(
      IdleLibraryMaintenance(
        repository: repository,
        child: NotesApp(repository: repository),
      ),
    );
    await binding.waitUntilFirstFrameRasterized;
    await _jsonFile('$control/ready.json', {...identity, 'pid': pid});
    var next = 1;
    while (true) {
      final input = File('$control/request-$next.json');
      if (!await input.exists()) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        continue;
      }
      final request =
          jsonDecode(await input.readAsString()) as Map<String, dynamic>;
      if (request['id'] != next) {
        throw StateError('Unexpected fixture command sequence');
      }
      var stopping = false;
      try {
        final Object? value;
        switch (request['op']) {
          case 'deferNextApply':
            business.deferNextApply = true;
            value = <String, dynamic>{};
          case 'seed':
            final folder = await repository.createFolder('同步资料');
            final png = base64Decode(
              'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+ip1sAAAAASUVORK5CYII=',
            );
            final asset = await repository.putAsset(
              png,
              filename: '原图.png',
              mimeType: 'image/png',
            );
            await repository.saveNotebook(
              Notebook(
                id: 'sync-note',
                title: '原稿',
                folderId: folder.id,
                pages: [
                  NotePage(
                    id: 'page',
                    objects: [
                      NoteObject(
                        id: 'ink',
                        type: ObjectType.ink,
                        points: [
                          const InkPoint(
                            1.23456789,
                            2.5,
                            pressure: .7,
                            tilt: .4,
                            orientation: .6,
                            time: 3,
                          ),
                          const InkPoint(
                            40.125,
                            50.75,
                            pressure: .8,
                            tilt: .5,
                            orientation: .7,
                            time: 8,
                          ),
                        ],
                      ),
                      NoteObject(
                        id: 'text',
                        type: ObjectType.text,
                        text: '完整中文正文',
                      ),
                      NoteObject(
                        id: 'image',
                        type: ObjectType.image,
                        assetId: asset.id,
                      ),
                    ],
                  ),
                ],
              ),
            );
            await repository.saveNotebook(
              Notebook(
                id: 'independent-note',
                title: '独立原稿',
                pages: [NotePage(id: 'other-page')],
              ),
            );
            value = {
              'noteId': 'sync-note',
              'otherId': 'independent-note',
              'folderId': folder.id,
              'assetId': asset.id,
            };
          case 'edit':
            final id = request['noteId'] as String;
            final note = await repository.loadNotebook(id);
            await repository.saveNotebook(
              note.copyWith(
                title: request['title'] as String,
                updatedAt: DateTime.now().toUtc(),
                pages: request.containsKey('text')
                    ? [
                        for (final page in note.pages)
                          page.copyWith(
                            objects: [
                              for (final object in page.objects)
                                object.id == 'text'
                                    ? object.copyWith(
                                        text: request['text'] as String,
                                      )
                                    : object,
                            ],
                          ),
                      ]
                    : note.pages,
              ),
            );
            value = <String, dynamic>{};
          case 'removeObject':
            final note = await repository.loadNotebook(
              request['noteId'] as String,
            );
            await repository.saveNotebook(
              note.copyWith(
                updatedAt: DateTime.now().toUtc(),
                pages: [
                  for (final page in note.pages)
                    page.copyWith(
                      objects: page.objects
                          .where((o) => o.id != request['objectId'])
                          .toList(),
                    ),
                ],
              ),
            );
            value = <String, dynamic>{};
          case 'createDisposable':
            final folder = await repository.createFolder('删除验收');
            await repository.saveNotebook(
              Notebook(
                id: 'deletion-note',
                title: '删除验收',
                folderId: folder.id,
                pages: [NotePage(id: 'deletion-page')],
              ),
            );
            value = {'noteId': 'deletion-note', 'folderId': folder.id};
          case 'renameFolder':
            await repository.renameFolder(
              request['folderId'] as String,
              request['name'] as String,
            );
            value = <String, dynamic>{};
          case 'trash':
            await repository.trashLibraryItems(
              folderIds: [request['folderId'] as String],
            );
            value = <String, dynamic>{};
          case 'purge':
            await repository.purgeTrashedItems(
              folderIds: [request['folderId'] as String],
            );
            value = <String, dynamic>{};
          case 'snapshot':
            final data = <Map<String, dynamic>>[];
            for (final note in repository.catalogEntries) {
              data.add((await repository.loadNotebook(note.id)).toJson());
            }
            final catalog = await repository.captureSyncCatalog();
            value = {
              'notes': data,
              'folders': repository.folders.map((f) => f.toJson()).toList(),
              'assets': catalog.assets.values.map((a) => a.toJson()).toList(),
              'proofCount': (await repository.store.keys())
                  .where((k) => k.startsWith('sync/applied-v1/'))
                  .length,
              'conflictCount': await sdkClient.call('conflict-count'),
            };
          case 'send':
            value = await business.withPreparedLibrary(
              (prepared) => sdkClient.call('submit', prepared),
            );
          case 'stop':
            await sdkClient.close();
            await bridge?.close();
            await repository.flushOrThrow();
            await repository.close();
            repo = null;
            bridge = null;
            stopping = true;
            value = <String, dynamic>{};
          default:
            value = await sdkClient.call(request['op'] as String, request);
        }
        await _jsonFile('$control/response-$next.json', {
          'id': next,
          'ok': true,
          'value': value,
        });
      } catch (error) {
        await _jsonFile('$control/response-$next.json', {
          'id': next,
          'ok': false,
          'error': '$error',
        });
      }
      next++;
      if (stopping) exit(0);
    }
  } catch (error) {
    await _jsonFile('$control/ready.json', {'error': '$error'});
    // Do not mask native lifetime/credential failures with an apparent success.
    stderr.writeln('Isolated Note host failed: $error');
    exitCode = 1;
    await bridge?.close();
    await repo?.close();
  }
}

// Known-revocation callbacks are local to each fixture worker. This isolated
// center has no revocation events; production callers supply their live policy.
bool _fixtureRevoked(NativeLinkEndpoint _) => false;

Future<NativeDispatchReport> _dispatchWorker(
  String dll,
  NativeDispatchWork work,
  int attachmentPort,
) => Isolate.run(
  () => GlobalSendNative.open(dll).pumpDispatchWindowsWork(
    work,
    options: NativeDispatchOptions(
      connectTimeoutMs: _ioTimeout,
      ioTimeoutMs: _ioTimeout,
      attachmentPort: attachmentPort,
    ),
    knownRevoked: _fixtureRevoked,
  ),
);

Future<void> _downloadWorker(String dll, NativeBatchDownloadWork work) =>
    Isolate.run(() {
      GlobalSendNative.open(dll)
          .runWindowsBatchDownloadWork(work, _fixtureRevoked);
    });

typedef _AllowedAttachment = ({
  String device,
  String app,
  String install,
  String space,
});

Future<void> _attachmentWorker(
  (SendPort, String, NativeBatchAttachmentServiceWork) input,
) async {
  final (reply, dll, work) = input;
  final core = GlobalSendNative.open(dll), controls = ReceivePort();
  var stopping = false;
  var allowed = <String, List<_AllowedAttachment>>{};
  controls.listen((dynamic row) {
    if (row == 'stop') {
      stopping = true;
      return;
    }
    final (SendPort ack, Map<String, List<_AllowedAttachment>> next) = row;
    allowed = next;
    ack.send(true);
  });
  reply.send(controls.sendPort);
  try {
    while (!stopping) {
      core.serveWindowsBatchAttachmentWorkOnce(
        work,
        acceptTimeoutMs: 50,
        ioTimeoutMs: _ioTimeout,
        knownRevoked: _fixtureRevoked,
        authorize: (source, target, destination, batch) =>
            source.applicationId == _fixtureApp &&
            source.spaceId == _space &&
            destination.applicationId == _fixtureApp &&
            (allowed[batch]?.any(
                  (a) =>
                      a.device == target.deviceId &&
                      a.app == target.applicationId &&
                      a.install == target.installationId &&
                      a.space == destination.spaceId,
                ) ??
                false),
      );
      await Future<void>.delayed(Duration.zero);
    }
    reply.send(true);
  } catch (error) {
    reply.send('$error');
  } finally {
    controls.close();
  }
}

Future<void> _sdkWorker((SendPort, Map<String, dynamic>) input) async {
  final (reply, config) = input;
  final core = loadNoteSyncSdk();
  final dll =
      '${File(Platform.resolvedExecutable).parent.path}/globalsend_sdk.dll';
  final privateRoot = config['sdkRoot'] as String;
  final controls = ReceivePort();
  final now = DateTime.now().millisecondsSinceEpoch;
  NoteSyncKeyStoreIdentity? identity;
  NativeBatchStore? store;
  NativeWindowsBatchListener? batchListener, attachmentListener;
  NoteSyncBusinessClient? client;
  NoteSyncDispatchWakeup? driver;
  NoteSyncReceiverExecution? receiving;
  Future<void> Function()? stopAttachmentWorker;
  try {
    Uint8List bytes(String value) => Uint8List.fromList(utf8.encode(value));
    final issuer = bytes(config['issuerPem'] as String),
        ca = bytes(config['caPem'] as String);
    if (config['createIdentity'] == true) {
      core.fetchCenterTrust(
        origin: config['origin'] as String,
        prefix: config['prefix'] as String,
        caPem: ca,
        expectedInstanceId: config['instanceId'] as String,
        expectedIssuerPublicKeyPem: issuer,
      );
    }
    NativeCenterOptions options(Uint8List certificate) => NativeCenterOptions(
      origin: config['origin'] as String,
      prefix: config['prefix'] as String,
      caPem: ca,
      instanceId: config['instanceId'] as String,
      issuerPublicKeyPem: issuer,
      installationId: config['installationId'] as String,
      applicationId: _fixtureApp,
      certificatePem: certificate,
    );
    final installation = config['installationId'] as String;
    final activeIdentity = config['createIdentity'] == true
        ? NoteSyncKeyStoreIdentity.create(
            sdk: core,
            applicationId: _fixtureApp,
            installationId: installation,
            certificateNotBeforeMs: now - 60000,
            certificateNotAfterMs: now + 86400000,
            statePath: '$privateRoot/identity-state',
            options: options,
          )
        : NoteSyncKeyStoreIdentity.open(
            sdk: core,
            applicationId: _fixtureApp,
            installationId: installation,
            statePath: '$privateRoot/identity-state',
            options: options,
          );
    identity = activeIdentity;
    final activeCenter = activeIdentity.center;
    if (config['createIdentity'] == true) {
      const fixtureName = 'Isolated Windows Note';
      final authorization = activeCenter.beginApplicationAuthorization(
        name: fixtureName,
        platform: 'windows',
      );
      activeCenter.enrollSigned(
        name: fixtureName,
        platform: 'windows',
        enrollmentCode:
            authorization.poll() ??
            (throw StateError('Fixture did not approve PKCE')),
        signer: activeIdentity.sign,
      );
    }
    activeCenter.refreshSigned(signer: activeIdentity.sign);
    String copy(NativeCenterField field) =>
        utf8.decode(activeCenter.copy(field)!);
    final device = copy(NativeCenterField.deviceId),
        group = copy(NativeCenterField.groupId),
        replica = copy(NativeCenterField.replicaId);
    final custody = await Directory('$privateRoot/attachments')
        .create(recursive: true);
    final activeStore = core.openBatchStore(
      NativeBatchOptions(
        databasePath: '$privateRoot/journal.sqlite',
        privateAttachmentRoot: custody.path,
        applicationId: _fixtureApp,
        spaceId: _space,
        replicaId: replica,
        maxRecordBytes: 64 * 1024 * 1024,
        maxAttachmentBytes: 64 * 1024 * 1024,
      ),
    );
    store = activeStore;
    final listener = core.openWindowsBatchListener(
      bindAddress: config['bindIp'] as String,
    );
    batchListener = listener;
    final sourceListener = core.openWindowsBatchListener(
      bindAddress: config['bindIp'] as String,
    );
    attachmentListener = sourceListener;
    final attachmentEvents = ReceivePort(),
        attachmentIterator = StreamIterator<dynamic>(attachmentEvents);
    await Isolate.spawn(_attachmentWorker, (
      attachmentEvents.sendPort,
      dll,
      sourceListener.createAttachmentServiceWork(
        center: activeCenter,
        store: activeStore,
        groupId: group,
      ),
    ));
    await attachmentIterator.moveNext();
    final attachmentControl = attachmentIterator.current as SendPort;
    Future<void>? attachmentStopped;
    stopAttachmentWorker = () => attachmentStopped ??= () async {
      attachmentControl.send('stop');
      try {
        await attachmentIterator.moveNext();
        if (attachmentIterator.current != true) {
          throw StateError('${attachmentIterator.current}');
        }
      } finally {
        await attachmentIterator.cancel();
        attachmentEvents.close();
      }
    }();
    Future<void> updateAttachmentScopes() async {
      final map = <String, List<_AllowedAttachment>>{};
      final through = activeStore.metadataSequence;
      var after = 0;
      while (true) {
        final page = activeStore.recoveryOutbound(
          afterSequence: after,
          throughSequence: through,
          scanLimit: 256,
          pendingOnly: false,
        );
        for (final batch in page.entries) {
          final plan = activeStore.dispatchPlan(batch.batchId);
          if (plan == null) continue;
          map[batch.batchId] = [
            for (final t in plan.targets)
              (
                device: t.deviceId,
                app: t.applicationId,
                install: t.installationId,
                space: t.spaceId,
              ),
          ];
        }
        if (!page.hasMore) break;
        after = page.nextSequence;
      }
      final ack = ReceivePort();
      try {
        attachmentControl.send((ack.sendPort, map));
        await ack.first;
      } finally {
        ack.close();
      }
    }

    await updateAttachmentScopes();
    NativeDispatchPlan? target;
    NativeDispatchReport? lastReport;
    var pumpStarted = 0, pumpFinished = 0;
    final errors = <String>[];
    NoteSyncDispatchWakeup newDriver() => NoteSyncDispatchWakeup(
      core: core,
      instanceId: config['instanceId'] as String,
      groupId: group,
      allowAutomaticSync: true,
      publish: (_) async {
        await updateAttachmentScopes();
        return <String, dynamic>{};
      },
      pump: () async {
        pumpStarted++;
        try {
          return await _dispatchWorker(
            dll,
            activeStore.createDispatchWork(center: activeCenter),
            sourceListener.port,
          );
        } finally {
          pumpFinished++;
        }
      },
      store: activeStore,
      pumpFile: (_) => throw UnsupportedError('Sync-only fixture'),
      onReport: (r) => lastReport = r,
      onError: (e, _) => errors.add('$e'),
    );
    var dispatchEnabled = config['startDispatch'] == true;
    reply.send({
      'ready': {
        'requests': controls.sendPort,
        'deviceId': device,
        'replicaId': replica,
        'installationId': config['installationId'],
        'applicationId': _fixtureApp,
        'spaceId': _space,
        'port': listener.port,
        'abi': core.abiVersion,
      },
    });
    await for (final dynamic raw in controls) {
      final request = raw as Map;
      try {
        final args = request['args'];
        final Object? value;
        switch (request['op']) {
          case 'attach':
            client = await NoteSyncBusinessClient.connect(args as SendPort);
            final receiver = NoteSyncWindowsReceiver(
              sdk: core,
              store: activeStore,
              center: activeCenter,
              listener: listener,
              groupId: group,
              catalogId: _catalog,
              client: client,
            );
            receiving = NoteSyncReceiverExecution(
              receiver: receiver,
              knownRevoked: _fixtureRevoked,
              runDownload: (work) => _downloadWorker(dll, work),
              acceptTimeoutMs: 50,
              ioTimeoutMs: _ioTimeout,
              onResult: (result) {
                final error = result.error;
                if (error != null &&
                    error is! NoteSyncEditorBusyException &&
                    error is! StoreConflictException) {
                  errors.add('$error');
                }
              },
              onError: (error, _) => errors.add('$error'),
            )..start();
            if (dispatchEnabled) {
              driver = newDriver();
              await driver.session.recovered;
            }
            value = <String, dynamic>{};
          case 'setTarget':
          case 'configurePeer':
            final fields = args as Map;
            final endpoint = NativeLinkEndpoint(
              deviceId: fields['deviceId'] as String,
              applicationId: fields['applicationId'] as String,
              installationId: fields['installationId'] as String,
            );
            target = NativeDispatchPlan(
              instanceId: config['instanceId'] as String,
              groupId: group,
              targets: [
                NativeDispatchTarget(
                  deviceId: endpoint.deviceId,
                  applicationId: endpoint.applicationId,
                  installationId: endpoint.installationId,
                  spaceId: fields['spaceId'] as String,
                ),
              ],
            );
            if (fields['publish'] == true) {
              activeCenter.publishDirectory(
                bytes(
                  jsonEncode({
                    'groupId': group,
                    'audience': [endpoint.deviceId],
                    'addresses': [
                      {'ip': config['bindIp'], 'port': listener.port},
                    ],
                    'service': 'syncBatch',
                    'capabilities': ['syncBatch'],
                  }),
                ),
              );
            }
            if (fields['approve'] == true) {
              final page = activeCenter.openDirectoryPage(
                group,
                service: 'syncBatch',
              );
              try {
                final directory =
                    jsonDecode(utf8.decode(page.copyJson())) as Map;
                int? expiry;
                for (final d in directory['devices'] as List) {
                  for (final installation
                      in (d as Map)['installations'] as List) {
                    if ((installation as Map)['installationId'] ==
                        endpoint.installationId) {
                      final payload = jsonDecode(
                        ((installation['credential'] as Map)['payload'])
                            as String,
                      ) as Map;
                      expiry = payload['expiresAt'] as int;
                    }
                  }
                }
                if (expiry == null) {
                  throw StateError(
                    'Approved installation absent from verified directory',
                  );
                }
                final old = activeCenter.getWindowsBatchWriteGrant(
                  groupId: group,
                  store: activeStore,
                  subject: endpoint,
                  knownRevoked: _fixtureRevoked,
                );
                page.approveListedBatchWrite(
                  installationId: endpoint.installationId,
                  store: activeStore,
                  expiresAtMs: expiry,
                  expectedVersion: old?.version ?? (generation: 0, revision: 0),
                  knownRevoked: _fixtureRevoked,
                );
              } finally {
                page.close();
              }
              driver?.signal(NativeDispatchSignal.authorizationChanged);
            }
            value = <String, dynamic>{};
          case 'submit':
            final prepared = args as NoteLibraryPreparedOutgoing, plan = target;
            if (plan == null) {
              throw StateError(
                'Select the exact target installation and space first',
              );
            }
            final submitted = await NoteSyncOutbox(
              sdk: core,
              store: activeStore,
              stagingDirectory: Directory('$privateRoot/staging'),
            ).submit(prepared, plan);
            if (submitted.noChanges) {
              value = {'noChanges': true};
              break;
            }
            await updateAttachmentScopes();
            driver?.signal(NativeDispatchSignal.reconciled);
            final notes = submitted.message.transactions
                .expand((t) => t.notebooks)
                .toList();
            value = {
              'noChanges': false,
              'batchId': submitted.batchId,
              'attachmentCount': submitted.attachmentCount,
              'noteKinds': notes.map((n) => n.kind.name).toList(),
              'inkUpsertCount': notes
                  .expand((n) => n.upserts.entries)
                  .where(
                    (e) =>
                        e.key.kind == NoteSyncRecordKind.object &&
                        decodeJsonMap(e.value)['type'] == 'ink',
                  )
                  .length,
            };
          case 'status':
            final fields = args as Map,
                batchId = fields['batchId'] as String,
                deviceId = fields['deviceId'] as String;
            final original = activeStore.dispatchPlan(batchId);
            final route = original?.targets
                .where((t) => t.deviceId == deviceId)
                .firstOrNull;
            value = {
              'stage': activeStore.progress(batchId, deviceId)?.stage.name,
              'waitingAuthorization': lastReport?.waitingAuthorization ?? 0,
              'waitingRecovery': lastReport?.waitingRecovery ?? 0,
              'dispatch': lastReport == null
                  ? null
                  : {
                      'attempted': lastReport!.attempted,
                      'transportStatus': lastReport!.transportStatus,
                      'peerStatus': lastReport!.peerStatus,
                      'directoryCacheStatus': lastReport!.directoryCacheStatus,
                      'retryAfterMs': lastReport!.retryAfterMs,
                      'moreToScan': lastReport!.moreToScan,
                      'unplanned': lastReport!.unplanned,
                      'started': pumpStarted,
                      'finished': pumpFinished,
                    },
              'errors': errors.toList(),
              if (route != null)
                'route': {
                  'deviceId': route.deviceId,
                  'applicationId': route.applicationId,
                  'installationId': route.installationId,
                  'spaceId': route.spaceId,
                },
            };
          case 'conflict-count':
            value = activeStore.conflictsList(_catalog)?.conflicts.length ?? 0;
          case 'stopDispatch':
            dispatchEnabled = false;
            await driver?.close();
            driver = null;
            value = <String, dynamic>{};
          case 'startDispatch':
            dispatchEnabled = true;
            driver ??= newDriver();
            await driver.session.recovered;
            value = <String, dynamic>{};
          case 'close':
            await driver?.close();
            await receiving?.close();
            await stopAttachmentWorker();
            await client?.close();
            client = null;
            value = <String, dynamic>{};
          default:
            throw StateError('Unknown isolated SDK command');
        }
        reply.send({'id': request['id'], 'ok': true, 'value': value});
        if (request['op'] == 'close') break;
      } catch (error) {
        reply.send({'id': request['id'], 'ok': false, 'error': '$error'});
      }
    }
  } catch (error) {
    reply.send({'startupError': '$error'});
  } finally {
    await driver?.close();
    await receiving?.close();
    try {
      await stopAttachmentWorker?.call();
    } finally {
      await client?.close();
      attachmentListener?.close();
      batchListener?.close();
      store?.close();
      identity?.close();
      controls.close();
    }
  }
}
