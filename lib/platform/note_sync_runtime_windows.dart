import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/services.dart';

import '../core/serial_queue.dart';
import '../core/models.dart' show newId;
import '../data/note_sync_profile.dart';
import '../data/library_models.dart' show encodeJson;
import 'native_sync_sdk.dart';
import 'note_sync_profile_store.dart';
import 'note_sync_runtime_identity.dart';
import 'note_sync_keystore_identity.dart'
    show NoteSyncIdentityError, NoteSyncKeyAbsent;
import 'note_sync_android_identity_bridge.dart';
import 'note_sync_android_attachments.dart';
import 'note_sync_android_transport_bridge.dart';

import 'package:globalsend_native/globalsend_image_edit.dart'
    show ImageEditHost;
import 'package:globalsend_native/globalsend_runtime.dart'
    show RuntimeDispatcher, readSdkSyncDirectoryPage;

import 'note_sync_outbound_index.dart';
import 'note_sync_addresses.dart';
import 'note_file_outbox.dart';
import 'note_sync_controller.dart';
import 'note_sync_apple_transfer_bridge.dart';
import 'note_sync_windows_association.dart';

part 'note_object_transport.dart';

typedef NoteObjectConfig = ({
  Map<String, ({String replica, int storeHandle, int round})> peers,
  int storeHandle,
});

typedef NoteFileSubmission = ({
  String requestId,
  NoteFileRecipient recipient,
  Uint8List bytes,
  String filename,
  String mimeType,
});

typedef NoteAuthorizationList = ({
  String username,
  List<NoteAppAuthorization> installations,
});

const _ioTimeout = 5000;
// Windows tries addresses serially. Give a stale first address a short TCP
// probe, without shortening TLS or the transfer on an established socket.
const _firstFileConnectMs = 150;
const _app = NoteSyncProfile.applicationId;
const _space = NoteSyncProfile.spaceId;

Uint8List _bytes(String text) => Uint8List.fromList(utf8.encode(text));

/// One actor owns the SDK identity. No repository or business writer is opened.
Future<void> noteSyncWindowsRuntime(
  (SendPort, Map<String, dynamic>) input,
) async {
  final (reply, config) = input;
  final requests = ReceivePort();
  NoteSyncRuntimeIdentity? identity;
  _Session? session;
  var draining = false;
  // A serial request may be waiting for a dispatch to finish. Only stop
  // scheduling here; the normal close request still owns native teardown.
  final drain = ReceivePort()
    ..listen((_) {
      draining = true;
      session?.beginDrain();
    });
  NoteSyncAndroidIdentityBridge? androidIdentity;
  NoteSyncAndroidTransportBridge? androidTransport;
  final transfers = Platform.isIOS ? NoteSyncAppleTransferClient(reply) : null;
  try {
    if (!Platform.isWindows && !Platform.isAndroid && !Platform.isIOS) {
      throw UnsupportedError('当前平台尚无文件发送服务');
    }
    if (Platform.isAndroid) {
      BackgroundIsolateBinaryMessenger.ensureInitialized(
        config['rootToken'] as RootIsolateToken,
      );
      androidIdentity = NoteSyncAndroidIdentityBridge();
      androidTransport = NoteSyncAndroidTransportBridge();
    }
    final core = loadNoteSyncSdk(
      packagedLibraryPath: config['dllPath'] as String?,
    );
    final root = config['sdkRoot'] as String;
    final testCa = config['testCenterCaPem'] as Uint8List?;
    final profiles = NoteSyncProfileStore.atSdkRoot(root);
    var profile = await profiles.read();
    Future<NoteSyncRuntimeIdentity> open(
      NoteSyncProfile p, {
      bool create = false,
    }) => NoteSyncRuntimeIdentity.open(
      core: core,
      profile: p,
      root: root,
      create: create,
      android: androidIdentity,
      appleEngineOwnerScope: config['appleEngineOwnerScope'] as int?,
      testCa: testCa,
    );
    // A prepared profile is open-only. A missing key must be repaired explicitly.
    final existing = profile;
    if (existing != null && (existing.keyPrepared || Platform.isIOS)) {
      // The old iPad build could stop after saving its intent but before
      // publishing the certificate. Retry read-only, even before login.
      try {
        identity = await open(existing);
      } on NoteSyncKeyAbsent {
        if (existing.keyPrepared) rethrow;
        // Only explicit login may create a key for this saved intent.
      }
      if (identity != null && !existing.keyPrepared) {
        await profiles.markKeyPrepared(existing);
        profile = await profiles.read();
      }
    }
    String? localDeviceName;
    Map<String, dynamic> identitySnapshot = {};
    // Call only before dispatch starts or while the session management gate
    // owns the center. Events and RPC responses borrow no native center handle.
    void refreshPublicIdentity() {
      final center = identity?.center;
      final state = center?.state();
      final registered = state?.hasRegistration == true;
      String? field(NativeCenterField f) {
        final bytes = center?.copy(f);
        return bytes == null ? null : utf8.decode(bytes);
      }

      identitySnapshot = {
        'registered': registered,
        'deviceName': localDeviceName,
        'supportsFileTransfer': core.supportsFileTransfer,
        'supportsObjects': core.abiVersion >= 0x1008a,
        'supportsImageRelay': ImageEditHost.isSupported(core.objectLibrary),
        'instanceId': profile?.instanceId,
        'applicationId': _app,
        'spaceId': _space,
        'installationId': profile?.installationId,
        'origin': profile?.origin,
        if (state != null)
          'centerState': {
            'hasRegistration': state.hasRegistration,
            'hasSession': state.hasSession,
            'hasCredential': state.hasCredential,
            'credentialExpiresAtMs': state.credentialExpiresAtMs,
          },
        if (registered) ...{
          'deviceId': field(NativeCenterField.deviceId),
          'groupId': field(NativeCenterField.groupId),
          'replicaId': field(NativeCenterField.replicaId),
        },
      };
    }

    refreshPublicIdentity();

    // The port preserves order: a changed identity reaches the controller
    // before the corresponding command completes, never in both messages.
    var published = identitySnapshot;
    void publishIdentity({bool requested = false}) {
      if (draining || (!requested && identical(published, identitySnapshot))) {
        return;
      }
      published = identitySnapshot;
      reply.send({'event': 'status', 'value': published});
    }

    String group() {
      final group = identitySnapshot['groupId'] as String?;
      if (group == null) throw StateError('请先登记本机安装');
      return group;
    }

    // Read the authenticated catalogue once. Receiving files, issuing image
    // invitations and exchanging notebooks are independent permissions.
    Future<NoteDeviceCatalog> readCatalog() async {
      await identity!.refresh();
      final rows = <NoteSyncDevice>[];
      final recipients = <NoteFileRecipient>[];
      final imageSenders = <NoteSyncDevice>[];
      String? after;
      do {
        final page = jsonDecode(
          utf8.decode(
            identity!.center.listDeviceCatalogPage(group(), after: after ?? ''),
          ),
        ) as Map;
        for (final raw in page['installations'] as List) {
          final row = raw as Map<String, dynamic>;
          if (row['deviceId'] == identitySnapshot['deviceId']) {
            localDeviceName = row['name'] as String?;
          }
          if (row['applicationId'] == _app) {
            if (row['installationId'] == profile!.installationId) continue;
            rows.add(NoteSyncDevice.fromJson(row));
          } else if (identitySnapshot['supportsImageRelay'] == true &&
              row['applicationId'] == noteGlobalSendApplicationId &&
              row['deviceId'] != identitySnapshot['deviceId']) {
            final sender = NoteSyncDevice.fromJson(row);
            if (!session!.denied(
              NativeLinkEndpoint(
                deviceId: sender.deviceId,
                applicationId: sender.applicationId,
                installationId: sender.installationId,
              ),
            )) {
              imageSenders.add(sender);
            }
          }
          if ((row['services'] as List? ?? const []).any(
            (service) =>
                service is Map &&
                service['service'] == 'fileTransfer' &&
                (service['capabilities'] as List? ?? const []).contains(
                  'receiveFiles',
                ),
          )) {
            final recipient = NoteFileRecipient.fromJson(row);
            // Keep the label for an existing local request, not as a new
            // destination. Other devices can share this machine's name.
            session!.fileLabels[recipient.key] = recipient;
            if (recipient.isRemoteFrom(
              identitySnapshot['deviceId'] as String?,
            )) {
              recipients.add(recipient);
            }
          }
        }
        after = page['nextAfter'] as String?;
      } while (after != null);
      return (notes: rows, files: recipients, imageSenders: imageSenders);
    }

    // withCenter serializes the directory call and joins it on shutdown.
    // Waiting for its turn must not block a send to an already selected
    // installation, even when the dialog has timed out the refresh.
    Future<void> replyCatalog(Object? id, _Session active, bool renewal) async {
      try {
        final listing = await active.withCenter(() async {
          final result = await readCatalog();
          // Both lanes are stopped here. Their restart restores the original
          // IDs; clear only the matching native directory retry deadlines.
          if (!renewal &&
              core.supportsDirectoryRefresh &&
              active.outbound.pending.isNotEmpty) {
            active.store.signalDirectoryRefreshed(
              instanceId: active.profile.instanceId,
              groupId: active.group,
            );
          }
          return result;
        });
        publishIdentity();
        reply.send({'id': id, 'ok': true, 'value': listing});
      } catch (error) {
        final offline = error is NativeCenterException && error.httpStatus == 0;
        reply.send({
          'id': id,
          'ok': false,
          'error': offline ? '暂时无法刷新设备目录，请稍后重试' : '读取接收设备失败，请刷新重试',
          if (offline) 'centerUnavailable': true,
          'busy':
              error is GlobalSendNativeException &&
              error.callStatus == NativeCallStatus.busy,
        });
      }
    }

    Future<void> replyObjectFrame(Map request, _Session active) async {
      try {
        await active.sendObject(
          Map<String, dynamic>.from(request['args'] as Map),
        );
        reply.send({'id': request['id'], 'ok': true, 'value': null});
      } catch (error, stack) {
        if (config['testPublishedIp'] != null) {
          reply.send({
            'event': 'status',
            'value': {
              'testNativeFailure': {
                'operation': 'object-frame',
                'type': error.runtimeType.toString(),
                if (error is GlobalSendNativeException) 'status': error.status,
                'stack': '$stack',
              },
            },
          });
        }
        reply.send({
          'id': request['id'],
          'ok': false,
          'error': error is StateError ? error.message : '同步连接未完成，请重试',
          'busy':
              error is GlobalSendNativeException &&
              error.callStatus == NativeCallStatus.busy,
        });
      }
    }

    Future<void> prepareIdentity(String origin, String prefix) async {
      // Validate the address before contacting it; the initial pin is
      // obtained through system HTTPS, never copied from another app.
      final proposed = NoteSyncProfile(
        origin: origin,
        prefix: prefix,
        instanceId: 'pending',
        issuerPublicKeyPem: 'pending',
        installationId: 'pending',
      );
      final old = profile;
      if (old != null &&
          (old.origin != proposed.origin || old.prefix != proposed.prefix)) {
        throw StateError('本机安装已绑定原账号中心');
      }
      final trust = androidIdentity != null
          ? await androidIdentity.fetchTrust(
              origin: proposed.origin,
              prefix: proposed.prefix,
              expectedInstanceId: old?.instanceId,
              expectedIssuerPublicKeyPem: old == null
                  ? null
                  : _bytes(old.issuerPublicKeyPem),
            )
          : core.fetchCenterTrust(
              origin: proposed.origin,
              prefix: proposed.prefix,
              caPem: testCa ?? Uint8List(0),
              windowsTrust: Platform.isWindows && testCa == null,
              appleTrust: Platform.isIOS && testCa == null,
              proxy: '',
              expectedInstanceId: old?.instanceId,
              expectedIssuerPublicKeyPem: old == null
                  ? null
                  : _bytes(old.issuerPublicKeyPem),
            );
      final bound = profile ??= NoteSyncProfile(
        origin: proposed.origin,
        prefix: proposed.prefix,
        instanceId: trust.instanceId,
        issuerPublicKeyPem: utf8.decode(trust.issuerPublicKeyPem),
        installationId: newId('note-installation'),
      );
      await profiles.create(bound);
      if (identity == null) {
        // The native keystore returns the actual owner on lookup. Keep it
        // through center attachment rather than closing it and probing twice.
        final android = androidIdentity;
        final mayCreate = android == null
            ? !bound.keyPrepared
            : await NoteSyncRuntimeIdentity.androidKeyMissing(
                profile: bound,
                android: android,
              );
        identity = await open(bound, create: mayCreate);
      }
      await profiles.markKeyPrepared(bound);
      profile = await profiles.read();
      if (session == null) refreshPublicIdentity();
    }

    NativeApplicationAuthorization? pendingLogin;
    String? approvedCode;
    String? loginName;
    void cancelLogin() {
      final pending = pendingLogin;
      pendingLogin = null;
      final exchanged = approvedCode != null;
      approvedCode = null;
      if (pending == null || exchanged) return;
      try {
        pending.cancel();
      } on NativeCenterException {
        // An offline or expired request cannot be consumed without the verifier.
      }
    }

    reply.send({
      'ready': {
        'requests': requests.sendPort,
        'drain': drain.sendPort,
        ...identitySnapshot,
      },
    });
    await for (final dynamic raw in requests) {
      final request = raw as Map;
      if (request['op'] == 'catalog' && session != null) {
        unawaited(
          replyCatalog(request['id'], session, request['args'] == true),
        );
        continue;
      }
      if (request['op'] == 'object-frame' && session != null) {
        // The network worker retains its borrow until completion. Continue
        // receiving file admissions while the object connection is active.
        unawaited(replyObjectFrame(request, session));
        continue;
      }
      try {
        final args = request['args'];
        Object? value;
        switch (request['op']) {
          case 'login-begin':
            cancelLogin();
            if (identity != null && session == null) refreshPublicIdentity();
            if (identitySnapshot['registered'] != true) {
              final origin =
                  profile?.origin ??
                  (testCa == null
                      ? 'https://123.207.180.163'
                      : config['loginTestOrigin'] as String);
              if (testCa != null && Uri.parse(origin).host != '127.0.0.1') {
                throw StateError('独立登录测试仅限本机');
              }
              await prepareIdentity(
                origin,
                profile?.prefix ?? (testCa == null ? '/globalsend' : '/gs'),
              );
            }
            if (identitySnapshot['registered'] == true) {
              break;
            }
            final host =
                (await androidIdentity?.deviceName() ?? Platform.localHostname)
                    .trim();
            loginName = host.isEmpty || host.toLowerCase() == 'localhost'
                ? (Platform.isAndroid ? 'Android 手机' : '冬冉Note')
                : String.fromCharCodes(host.runes.take(60));
            final authorization = identity!.center
                .beginApplicationAuthorization(
                  name: loginName,
                  platform: Platform.operatingSystem,
                );
            pendingLogin = authorization;
            value = NoteLoginRequest(
              authorization.id,
              '${profile!.origin}${profile!.prefix}',
            );
          case 'login-poll':
            final pending = pendingLogin;
            if (pending == null || pending.id != args) {
              throw StateError('登录请求已结束');
            }
            try {
              approvedCode ??= pending.poll();
              value = approvedCode != null;
            } on NativeCenterException catch (error) {
              if (error.httpStatus == 410 || error.httpStatus == 403) {
                pendingLogin = null;
                throw StateError(
                  error.httpStatus == 410 ? '登录请求已过期，请重新登录' : '授权已失效，请重新登录',
                );
              }
              rethrow;
            }
          case 'login-complete':
            final code = approvedCode;
            if (pendingLogin?.id != args || code == null) {
              throw StateError('登录请求已结束');
            }
            approvedCode = null;
            pendingLogin = null;
            if (session == null) refreshPublicIdentity();
            if (identitySnapshot['registered'] != true) {
              await identity!.enroll(loginName!, code);
              refreshPublicIdentity();
            }
          case 'login-cancel':
            if (pendingLogin?.id == args) cancelLogin();
          case 'associate-android':
            cancelLogin();
            if (!Platform.isAndroid) {
              throw UnsupportedError('当前平台不支持 Android 关联');
            }
            if (session == null) refreshPublicIdentity();
            if (identitySnapshot['registered'] != true) {
              final approval = Map<String, dynamic>.from(args as Map);
              final location = NoteSyncAssociationCenter.parse(
                approval['centerUrl'],
              );
              final credential = approval['joinCredential'];
              final expiry = approval['expiresAtMs'];
              if (approval['applicationId'] != _app ||
                  credential is! String ||
                  credential.isEmpty ||
                  expiry is! int ||
                  expiry <= DateTime.now().millisecondsSinceEpoch) {
                throw const FormatException('GlobalSend 授权无效或已过期');
              }
              await prepareIdentity(location.origin, location.prefix);
              if (identitySnapshot['registered'] != true) {
                await identity!.join(credential);
                refreshPublicIdentity();
              }
            }
          case 'associate-local':
            cancelLogin();
            // A join may have committed before an earlier call reported an
            // error. Consult the original center, not a stale UI snapshot.
            if (identity != null && session == null) refreshPublicIdentity();
            if (identitySnapshot['registered'] == true) {
              break;
            }
            if (!Platform.isWindows) {
              throw UnsupportedError('当前平台暂无法关联本机 GlobalSend');
            }
            if (!core.supportsWindowsLocalJoin) {
              throw UnsupportedError('请更新当前版本后关联 GlobalSend');
            }
            Map<String, dynamic> localRequest(
              Map<String, dynamic> Function() operation,
            ) {
              try {
                return operation();
              } on GlobalSendNativeException catch (error) {
                if ({
                  NativeCallStatus.notSupported,
                  NativeCallStatus.noContent,
                  NativeCallStatus.notReady,
                }.contains(error.callStatus)) {
                  throw StateError('请打开或更新本机 GlobalSend 后重试');
                }
                if (error.callStatus == NativeCallStatus.deadlineExceeded) {
                  throw StateError('等待 GlobalSend 授权超时，请重试');
                }
                if (error.callStatus == NativeCallStatus.authenticationFailed) {
                  throw StateError('本机 GlobalSend 身份核验失败，请确认安装来源');
                }
                rethrow;
              }
            }
            final discovered = noteSyncDiscoveredCenter(
              localRequest(
                () => core.discoverLocalGlobalSendWindows(applicationId: _app),
              ),
            );
            await prepareIdentity(discovered.origin, discovered.prefix);
            if (identitySnapshot['registered'] == true) {
              break;
            }
            final key = identity!.keyStore!;
            final publicKey = key.publicKeyPem;
            final approval = localRequest(
              () => core.requestLocalGlobalSendJoinWindows(
                applicationId: _app,
                installationId: profile!.installationId,
                publicKeyPem: publicKey,
                signer: key.sign,
              ),
            );
            try {
              final credential = noteSyncApprovedCredential(
                approval,
                discovered: discovered,
                profile: profile!,
                publicKeyPem: publicKey,
                nowMillis: DateTime.now().millisecondsSinceEpoch,
              );
              if (credential != null) {
                await identity!.join(credential);
                refreshPublicIdentity();
              }
            } finally {
              // Only the protected pipe and this original executor carry it.
              approval.remove('joinCredential');
            }
          case 'rename-device':
            final name = (args as String).trim();
            if (name.isEmpty ||
                name.runes.length > 80 ||
                name.contains('\u0000')) {
              throw StateError('设备名称应为 1 至 80 个字符');
            }
            await session!.withCenter(() async {
              await identity!.refresh();
              identity!.center.renameDevice(name);
              localDeviceName = name;
            });
          case 'object-config':
            final active = session!;
            final a = args as Map;
            final library = a['library'] as String;
            final selected = (a['selected'] as Map).cast<String, String>();
            final images = (a['imageAudience'] as Set).cast<String>();
            value = await active.withCenter(() async {
              if (active.objects?.library != library) {
                await active.objects?.close();
                active.objects = null;
              }
              final objects = active.objects ??= _ObjectTransport(
                active,
                reply,
                library,
                Directory(a['root'] as String),
                config['testPublishedIp'] as String?,
              );
              try {
                await active.identity.refresh();
                final peers = await objects.reconcile(selected, images);
                return (
                  peers: peers,
                  storeHandle: images.isEmpty
                      ? 0
                      : objects.store.objectStoreHandle,
                );
              } finally {
                if (selected.isEmpty && images.isEmpty) {
                  await objects.close();
                  active.objects = null;
                }
              }
            });
          case 'object-frame':
            throw StateError('同步连接已更改');
          case 'object-ready':
            final ready = args as Map;
            await session!.withObjectIdle(
              () => session!.objects!.ready(
                (ready['peers'] as Set).cast<String>(),
                images: ready['images'] == true,
              ),
            );
          case 'object-stop':
            await session?.withObjectIdle(() async {
              await session?.objects?.close();
              session?.objects = null;
            });
          case 'account-authorizations':
            value = await session!.withCenter(() async {
              await identity!.refresh();
              final center = identity!.center;
              final rows = <NoteAppAuthorization>[];
              var page = center.accountAuthorizations(includeActivity: true);
              final accountId = page.accountId;
              final username = page.username;
              while (true) {
                if (page.accountId != accountId ||
                    page.applicationId != _app ||
                    page.installationId != profile!.installationId ||
                    page.deviceId != identitySnapshot['deviceId']) {
                  throw StateError('账号已切换，请刷新');
                }
                for (final entry in page.installations) {
                  final active = entry.lastActiveAt;
                  rows.add(
                    NoteAppAuthorization(
                      device: NoteSyncDevice(
                        deviceId: entry.deviceId,
                        installationId: entry.installationId,
                        applicationId: page.applicationId,
                        name:
                            NoteSyncDevice.displayName(
                              entry.name,
                              entry.platform,
                            ) ??
                            entry.deviceId,
                        platform: entry.platform,
                      ),
                      createdAt: DateTime.parse(entry.createdAt).toLocal(),
                      lastActiveAt: active == null
                          ? null
                          : DateTime.tryParse(active)?.toLocal(),
                      current: entry.current,
                      canRevoke: entry.canRevoke,
                    ),
                  );
                }
                final next = page.nextAfter;
                if (next == null || next.isEmpty) break;
                page = center.accountAuthorizations(
                  after: next,
                  includeActivity: true,
                );
              }
              return (username: username, installations: rows);
            });
          case 'catalog':
            throw StateError('请先登录账号');
          case 'file-submit':
            _Session._fileTrace('rpc');
            if (session == null) throw StateError('请先登录账号');
            final send = args as NoteFileSubmission;
            if (!send.recipient.isRemoteFrom(
              identitySnapshot['deviceId'] as String?,
            )) {
              throw StateError('请选择其他设备');
            }
            value = await session.submitFile(send);
          case 'file-transfers':
            value = session?.fileTransfers() ?? <NoteFileTransfer>[];
          case 'file-transfer':
            value = session?.fileTransfer(args as String);
          case 'file-cancel':
            if (session == null) throw StateError('请先登录账号');
            await session.cancelFile(args as String);
            value = null;
          case 'revoke-app-authorization':
            final active = session!;
            final peer = args as NoteSyncDevice;
            if (peer.applicationId != _app ||
                peer.installationId == profile?.installationId) {
              throw StateError('授权已变化，请刷新');
            }
            await active.withCenter(() async {
              await identity!.refresh();
              identity!.center.revokeAppAuthorization(
                deviceId: peer.deviceId,
                installationId: peer.installationId,
              );
            });
          case 'status':
            publishIdentity(requested: true);
          case 'foreground':
            await session?.foreground(rebind: args == true);
            value = null;
          case 'attach':
            if (identitySnapshot['registered'] != true) {
              throw StateError('请先登记本机安装');
            }
            if (session != null) throw StateError('业务执行者已连接');
            identity!.declareFiles();
            session = await _Session.start(
              core,
              identity!,
              profile!,
              '$root/file-delivery-v1',
              config['dllPath'] as String? ??
                  (Platform.isAndroid
                      ? 'libglobalsend_sdk.so'
                      : '${File(Platform.resolvedExecutable).parent.path}/globalsend_sdk.dll'),
              config['bindIp'] as String? ?? '0.0.0.0',
              refreshPublicIdentity,
              androidTransport,
              drainRequested: () => draining,
              transfers: transfers,
              testConfig: config,
            );
            if (draining) session.beginDrain();
            value = null;
          case 'execution-checkpoint':
            await session?.checkpointExecution();
            value = null;
          case 'execution-resume':
            await session?.resumeExecution();
            value = null;
          case 'close':
            cancelLogin();
            final signOut =
                args == 'exit-sync' && identitySnapshot['registered'] == true;
            if (signOut) {
              // Obtain a live session before cancelling any work. No borrower
              // may survive signOut(), which closes the center on success.
              if (session != null) {
                await session.withCenter(identity!.refresh);
                session.cancelOnClose = true;
              } else {
                await identity!.refresh();
              }
            }
            await session?.close();
            if (signOut) identity!.center.signOut();
            value = null;
          default:
            throw UnsupportedError('未知发送操作');
        }
        if (request['op'] != 'close') publishIdentity();
        reply.send({'id': request['id'], 'ok': true, 'value': value});
        if (request['op'] == 'close') break;
      } catch (error, stack) {
        // Enrollment input and native transport diagnostics may contain secrets.
        if (config['testPublishedIp'] != null &&
            (error is GlobalSendNativeException ||
                error is NativeCenterException ||
                request['op'].toString().startsWith('object-'))) {
          reply.send({
            'event': 'status',
            'value': {
              'testNativeFailure': {
                'operation': request['op'],
                'type': error.runtimeType.toString(),
                if (error is GlobalSendNativeException) 'status': error.status,
                if (error is NativeCenterException) 'status': error.status,
                'stack': '$stack',
              },
            },
          });
        }
        final managementError =
            error is NativeCenterException &&
                (request['op'] == 'rename-device' ||
                    request['args'] == 'exit-sync')
            ? switch (error.httpStatus) {
                409 when error.status == 21 => '请先将设备管理权转给其他安装，再退出账号',
                403 => '请使用管理此设备的应用修改设备名称',
                404 => '当前账号中心尚不支持此操作',
                _ => '无法完成操作，请检查账号中心连接后重试',
              }
            : null;
        final accountError =
            error is NativeCenterException &&
                (request['op'] == 'account-authorizations' ||
                    request['op'] == 'revoke-app-authorization')
            ? switch (error.httpStatus) {
                409 => '请先转交目标设备的管理权',
                401 => '登录已过期，请重新登录',
                403 => '当前账号无权管理此授权',
                404 => '未找到授权，请刷新',
                _ => '无法连接账号中心，请重试',
              }
            : null;
        final safe = error is UnsupportedError
            ? error.message
            : error is StateError
            ? error.message
            : error is GlobalSendNativeException
            ? '发送服务操作失败（${error.status}）'
            : error is NativeCenterException
            ? '账号中心操作失败（${error.status}）'
            : error is FormatException
            ? error.message
            : '发送操作未完成；原安装和任务已保留';
        reply.send({
          'id': request['id'],
          'ok': false,
          'error': accountError ?? managementError ?? safe,
          if (error is NoteSyncIdentityError && identity == null)
            'identityFailure': true,
          'busy':
              error is GlobalSendNativeException &&
              error.callStatus == NativeCallStatus.busy,
        });
      }
    }
  } catch (error) {
    final status = switch (error) {
      NativeCenterException() => error.callStatus,
      GlobalSendNativeException() => error.callStatus,
      _ => null,
    };
    final message = switch (status) {
      NativeCallStatus.busy => '另一个窗口正在使用发送服务，请关闭该窗口后重试',
      NativeCallStatus.persistenceError => '无法读取本机发送状态，请检查存储空间和权限',
      NativeCallStatus.authenticationFailed => '无法验证本机设备身份',
      _ when error is NoteSyncIdentityError => error.message,
      _ when error is FormatException => '本机发送配置格式无效',
      _ when error is UnsupportedError => '当前版本缺少所需的发送组件',
      _ => '文件发送服务启动失败，请重试',
    };
    reply.send({
      'startupError': message,
      'busy': status == NativeCallStatus.busy,
    });
  } finally {
    await session?.close();
    await transfers?.finishAfterDrain();
    await androidTransport?.close();
    identity?.closeCenter();
    await androidIdentity?.close();
    drain.close();
    requests.close();
    reply.send({'event': 'nativeDrained'});
    if (config['testPublishedIp'] != null) {
      reply.send({
        'event': 'status',
        'value': {'testClosePhase': 'resourcesClosed'},
      });
    }
    // Flutter's background messenger owns a permanent ReceivePort. All SDK,
    // Java and business work is drained above; returning alone cannot produce
    // the onExit event awaited by the Android controller.
    if (Platform.isAndroid) Isolate.exit();
  }
}

Future<NativeDispatchReport> _dispatchWorker(
  String dll,
  NativeDispatchWork work,
  int attachmentPort,
  String groupId,
  String installationId,
  int connectTimeoutMs, [
  String? requestId,
]) => Isolate.run(() {
  final core = loadNoteSyncSdk(
    packagedLibraryPath: Platform.isIOS ? null : dll,
  );
  final options = NativeDispatchOptions(
    connectTimeoutMs: connectTimeoutMs,
    ioTimeoutMs: _ioTimeout,
    attachmentPort: attachmentPort,
  );
  bool denied(NativeLinkEndpoint peer) =>
      _workDenied(core, work.centerId, groupId, peer);
  if (requestId != null) {
    // Only this user's file, on a direct connection. The regular worker
    // retains its own sync mode, relay policy and in-flight connection.
    return Platform.isIOS
        ? core.pumpAppleFileDispatchWork(
            work,
            requestId: requestId,
            options: options,
            knownRevoked: denied,
          )
        : core.pumpFileDispatchWindowsWork(
            work,
            requestId: requestId,
            options: options,
            knownRevoked: denied,
          );
  }
  if (Platform.isIOS) {
    // The SDK calls the synchronous signer on this worker. Borrow only the
    // original installation's Keychain entry, and only if a signature is needed.
    NativeKeyStoreIdentity? signingKey;
    try {
      return core.pumpAppleRestrictedRelayBatchDispatchWork(
        work,
        options: options,
        knownRevoked: denied,
        signer: (message) {
          final key = signingKey ??= core.openKeyStoreIdentity(
            applicationId: _app,
            installationId: installationId,
          );
          return key.sign(message);
        },
      );
    } finally {
      signingKey?.close();
    }
  }
  return core.pumpDispatchWindowsWork(
    work,
    restrictedRelay: true,
    options: options,
    knownRevoked: denied,
  );
});

typedef _AllowedAttachment = ({
  String device,
  String app,
  String install,
  String space,
});

/// One listener can serve only one TLS exchange. Each worker borrows its
/// own native listener but the same installation, revocation gate and store.
class _AttachmentExecutor {
  _AttachmentExecutor(this._onFailure);
  final void Function() _onFailure;
  final _ready = Completer<SendPort>();
  final _exit = Completer<void>();
  final _waiting = <int, Completer<void>>{};
  int _next = 0;
  bool _stopping = false;
  bool get failed => _exit.isCompleted;

  static Future<_AttachmentExecutor> start(
    _Session owner,
    NativeBatchAttachmentServiceWork work,
    void Function() handleFailure,
  ) async {
    final executor = _AttachmentExecutor(handleFailure);
    final events = ReceivePort();
    events.listen((dynamic message) {
      if (message is SendPort) {
        executor._ready.complete(message);
      } else if (message is int) {
        executor._waiting.remove(message)?.complete();
      } else if (message == null) {
        // Always join the isolate itself, not the last successful response.
        events.close();
        executor._exit.complete();
        if (!executor._ready.isCompleted) {
          executor._ready.completeError(StateError('附件服务未启动'));
        }
        for (final waiting in executor._waiting.values) {
          waiting.completeError(StateError('附件服务已退出'));
        }
        executor._waiting.clear();
        if (!executor._stopping) executor._onFailure();
      }
    });
    try {
      await Isolate.spawn(
        _attachmentWorker,
        (events.sendPort, owner.dll, work, owner.group),
        onError: events.sendPort,
        onExit: events.sendPort,
      );
    } catch (_) {
      events.close();
      rethrow;
    }
    executor._control = await executor._ready.future;
    return executor;
  }

  late final SendPort _control;
  Future<void> send(Object command, {bool wait = true}) {
    if (failed || _stopping) throw StateError('附件服务已退出');
    if (!wait) {
      _control.send((0, command));
      return Future.value();
    }
    final ack = Completer<void>();
    final id = ++_next;
    _waiting[id] = ack;
    _control.send((id, command));
    return ack.future;
  }

  Future<void> stop() {
    if (!_stopping) {
      _stopping = true;
      _control.send('stop');
    }
    return _exit.future;
  }
}

Future<void> _attachmentWorker(
  (SendPort, String, NativeBatchAttachmentServiceWork, String) input,
) async {
  final (reply, dll, work, groupId) = input;
  final core = loadNoteSyncSdk(
        packagedLibraryPath: Platform.isIOS ? null : dll,
      ),
      controls = ReceivePort();
  var stopping = false;
  var paused = false;
  Completer<void>? resumed;
  var allowed = <String, List<_AllowedAttachment>>{};
  controls.listen((dynamic row) {
    if (row == 'stop') {
      stopping = true;
      resumed?.complete();
      resumed = null;
      return;
    }
    final (int ticket, Object command) = row;
    if (command is bool) {
      paused = command;
    } else {
      allowed = command as Map<String, List<_AllowedAttachment>>;
    }
    if (!paused && allowed.isNotEmpty) {
      resumed?.complete();
      resumed = null;
    }
    if (ticket != 0) reply.send(ticket);
  });
  reply.send(controls.sendPort);
  try {
    while (!stopping) {
      // Keep the bound port, but do not enter the native accept loop when
      // every request would be denied. Scope updates and stop still wake us.
      if (paused || allowed.isEmpty) {
        resumed ??= Completer<void>();
        await resumed!.future;
        continue;
      }
      final serve = Platform.isIOS
          ? core.serveAppleBatchAttachmentOnce
          : core.serveWindowsBatchAttachmentWorkOnce;
      try {
        serve(
          work,
          acceptTimeoutMs: 50,
          ioTimeoutMs: _ioTimeout,
          knownRevoked: (peer) =>
              _workDenied(core, work.centerId, groupId, peer),
          authorize: (source, target, destination, batch) =>
              source.applicationId == _app &&
              source.spaceId == _space &&
              destination.applicationId == target.applicationId &&
              (allowed[batch]?.any(
                    (a) =>
                        a.device == target.deviceId &&
                        a.app == target.applicationId &&
                        a.install == target.installationId &&
                        a.space == destination.spaceId,
                  ) ??
                  false),
        );
      } on GlobalSendNativeException catch (error) {
        // An individual peer disconnect or a busy store does not retire
        // the attachment listener (and thus the paired control endpoint).
        if (!isNoteSyncConnectionError(error) &&
            error.callStatus != NativeCallStatus.busy) {
          rethrow;
        }
        await Future<void>.delayed(const Duration(milliseconds: 50));
        continue;
      }
      await Future<void>.delayed(Duration.zero);
    }
    reply.send(true);
  } catch (error) {
    reply.send('$error');
  } finally {
    controls.close();
  }
}

bool _workDenied(
  GlobalSendNative core,
  int centerId,
  String groupId,
  NativeLinkEndpoint peer,
) {
  try {
    return core.peerDeniedForCenterWork(
      centerId: centerId,
      groupId: groupId,
      peer: peer,
    );
  } catch (_) {
    return true;
  }
}

class _Session {
  _Session(
    this.core,
    this.identity,
    this.profile,
    this.root,
    this.dll,
    this.group,
    this.boundAddress,
    this.androidTransport,
  );
  final GlobalSendNative core;
  final NoteSyncRuntimeIdentity identity;
  final NoteSyncProfile profile;
  final NoteSyncAndroidTransportBridge? androidTransport;
  final String root, dll, group, boundAddress;
  late NativeBatchStore store;
  _ObjectTransport? objects;
  late final outbound = NoteSyncOutboundIndex(store);
  NoteSyncAppleTransferClient? transfers;
  final transferTargets = <String, List<NativeDispatchTarget>>{};
  Timer? transferProgressTimer;
  Future<void>? transferProgress;
  bool executionPaused = false, reconcilingTransfers = false;
  final bindings = <String, _Binding>{};
  final errors = <String, String>{};
  final fileLabels = <String, NoteFileRecipient>{};
  bool closing = false;
  bool draining = false;

  bool hasStore = false, cancelOnClose = false;
  int sourcePort = 0;
  late void Function() onIdentityRefreshed;
  RuntimeDispatcher? driver;
  Future<void>? closingFuture;
  // Management borrows one account. File admissions share its ordering,
  // but the actual object sends must remain concurrent.
  final _management = SerialQueue();
  final _objectSends = <Future<void>>{};
  int _objectFences = 0;
  Timer? retry;

  void beginDrain() {
    draining = true;
    retry?.cancel();
  }

  Future<void> sendObject(Map<String, dynamic> args) {
    if (closing || draining || executionPaused || _objectFences != 0) {
      return Future.error(StateError('同步连接正在更新，请重试'));
    }
    final transport = objects;
    if (transport == null || transport.library != args['library']) {
      return Future.error(StateError('同步连接已更改'));
    }
    final sending = transport.send(
      args['peer'] as String,
      args['replica'] as String,
      args['frame'] as Uint8List,
    );
    _objectSends.add(sending);
    return sending.whenComplete(() => _objectSends.remove(sending));
  }

  Future<void> _drainObjectSends() async {
    await Future.wait([
      for (final sending in _objectSends)
        sending.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    ]);
  }

  Future<T> withObjectIdle<T>(Future<T> Function() action) {
    // Fence synchronously, before queuing behind an earlier management call.
    // No new worker may borrow a route that this action could retire.
    _objectFences++;
    return _management
        .run(() async {
          await _drainObjectSends();
          return action();
        })
        .whenComplete(() => _objectFences--);
  }

  Future<T> withCenter<T>(
    FutureOr<T> Function() action, {
    bool centerOperation = true,
  }) => withObjectIdle(() async {
    if (closing) throw StateError('文件发送服务正在关闭');
    await _stopDispatch();
    try {
      final value = await action();
      if (centerOperation) onIdentityRefreshed();
      return value;
    } finally {
      _restart();
    }
  });
  void _restart() {
    if (closing || draining || executionPaused || !hasStore) return;
    try {
      if (outbound.pending.isEmpty) return;
      if (bindings.isEmpty) {
        _retry();
        return;
      }
      _dispatcher().wake();
    } catch (_) {
      _retry();
    }
  }

  Future<void> _stopDispatch() async {
    retry?.cancel();
    retry = null;
    await driver?.close();
    driver = null;
  }

  void _retry() {
    if (closing || draining || executionPaused) return;
    retry ??= Timer(const Duration(seconds: 5), () {
      retry = null;
      unawaited(
        foreground().catchError((Object _) {
          _retry();
        }),
      );
    });
  }

  void _settled(String? id, NativeDispatchReport report) {
    if (closing || draining || executionPaused) return;
    if (id != null && report.retryAfterMs < 0) driver?.wake();
    if (report.retryAfterMs < 0 || report.peerStatus != 0) {
      unawaited(
        _management
            .run(() async {
              if (!closing && !draining && !executionPaused) {
                await updateScopes();
              }
            })
            .catchError((Object _) {
              _retry();
            }),
      );
      if (transfers != null) unawaited(reconcileTransferExecution());
    }
  }

  RuntimeDispatcher _dispatcher() {
    final current = driver;
    if (current != null) return current;
    final restored = driver = RuntimeDispatcher(
      store: store,
      general: () => _pump(null),
      file: _pump,
      onReport: _settled,
      onError: (_, _) => _retry(),
    );
    // A refresh or foreground rebind closes the SDK's in-memory file lane.
    // Restore its original requests after attachment scopes are ready instead
    // of leaving recovered screenshots solely to the general scheduler.
    for (final batch in outbound.pending) {
      if (batch.batchId.startsWith('note-export_') &&
          outbound.plan(batch.batchId)?.service == 'fileTransfer') {
        restored.fileReady(batch.batchId);
      }
    }
    return restored;
  }

  Future<NativeDispatchReport> _pump(String? id) async {
    final work = store.createDispatchWork(center: identity.center);
    final bridge = androidTransport;
    if (id != null) _fileTrace('pump-start');
    final NativeDispatchReport report;
    if (bridge != null) {
      report = await (id == null
          ? bridge.pump(work, group, sourcePort)
          : bridge.pumpFile(work, group, sourcePort, id));
    } else {
      report = await _dispatchWorker(
        dll,
        work,
        sourcePort,
        group,
        profile.installationId,
        id == null ? _ioTimeout : _firstFileConnectMs,
        id,
      );
    }
    if (id != null) {
      _fileTrace(
        'pump-end attempted=${report.attempted} '
        'transport=${report.transportStatus} peer=${report.peerStatus} '
        'retryMs=${report.retryAfterMs}',
      );
    }
    return report;
  }

  bool denied(NativeLinkEndpoint peer) {
    try {
      return identity.center.peerDenied(
        group,
        peer.deviceId,
        peer.applicationId,
        peer.installationId,
      );
    } catch (_) {
      return true;
    }
  }

  static Future<_Session> start(
    GlobalSendNative core,
    NoteSyncRuntimeIdentity identity,
    NoteSyncProfile profile,
    String root,
    String dll,
    String bind,
    void Function() onIdentityRefreshed,
    NoteSyncAndroidTransportBridge? androidTransport, {
    required bool Function() drainRequested,
    NoteSyncAppleTransferClient? transfers,
    Map<String, Object?> testConfig = const {},
  }) async {
    final group = utf8.decode(identity.center.copy(NativeCenterField.groupId)!);
    final s =
        _Session(
            core,
            identity,
            profile,
            root,
            dll,
            group,
            bind,
            androidTransport,
          )
          ..transfers = transfers
          ..onIdentityRefreshed = onIdentityRefreshed;
    s.sourcePort = testConfig['testAttachmentPort'] as int? ?? 0;
    try {
      final custody = await Directory('$root/attachments')
          .create(recursive: true);
      s.store = core.openBatchStore(
        NativeBatchOptions(
          databasePath: '$root/journal.sqlite',
          privateAttachmentRoot: custody.path,
          applicationId: _app,
          spaceId: _space,
          replicaId: utf8.decode(
            identity.center.copy(NativeCenterField.replicaId)!,
          ),
          maxRecordBytes: 256 * 1024 * 1024,
          maxAttachmentBytes: 256 * 1024 * 1024,
        ),
        engineOwnerScope: identity.engineOwnerScope,
      );
      s.hasStore = true;
      // The recipient can grant access while this sender is still open.
      // Let the SDK recheck the original queued route on its own backoff.
      s.store.setAuthorizationRevalidation(true);

      if (!drainRequested()) await s.foreground();
      return s;
    } catch (_) {
      // start failure is reported; resources already created remain owned here
      // until their active work has drained.
      await s.close();
      rethrow;
    }
  }

  Future<void> _closeSources() async {
    for (final address in bindings.keys.toList()) {
      await bindings[address]!.close();
      bindings.remove(address);
    }
  }

  Future<void> _prepareSources() async {
    if (outbound.pending.isNotEmpty && bindings.isEmpty) {
      for (final address in await noteSyncLocalAddresses(boundAddress)) {
        final binding = _Binding(this, address);
        try {
          await binding.open();
          bindings[address] = binding;
        } catch (_) {
          await binding.close();
        }
      }
    }
    await updateScopes();
  }

  Future<void> foreground({bool rebind = false}) => _management.run(() async {
    if (closing || draining || executionPaused) return;
    if (rebind) objects?.needsRebind = true;
    await _stopDispatch();
    if (rebind || bindings.values.any((b) => b.failed)) await _closeSources();
    if (outbound.pending.isEmpty) return;
    try {
      await _prepareSources();
      if (rebind) store.signalDispatch(NativeDispatchSignal.networkChanged);
    } finally {
      _restart();
    }
  });
  Future<void> updateScopes() async {
    final map = <String, List<_AllowedAttachment>>{};
    final rows = outbound.pending;
    for (final batch in rows) {
      if (batch.attachmentCount == 0) continue;
      final plan = outbound.plan(batch.batchId);
      if (plan == null || plan.service != 'fileTransfer') continue;
      final pending = {
        for (final target in batch.targets)
          if (!target.cancelled && target.stage != NativeBatchStage.applied)
            target.deviceId,
      };
      map[batch.batchId] = [
        for (final t in plan.targets)
          if (pending.contains(t.deviceId))
            (
              device: t.deviceId,
              app: t.applicationId,
              install: t.installationId,
              space: t.spaceId,
            ),
      ];
    }
    await Future.wait([
      for (final binding in bindings.values) binding.updateScopes(map),
    ]);
  }

  Future<void> checkpointExecution() {
    executionPaused = true;
    transferProgressTimer?.cancel();
    transferProgressTimer = null;
    return _management.run(() async {
      await _stopDispatch();
      await _closeSources();
    });
  }

  Future<void> resumeExecution() async {
    if (!executionPaused) return;
    executionPaused = false;
    startTransferProgressSampling();
    await foreground(rebind: true);
  }

  Future<void> protectTransfer(
    String id,
    List<NativeDispatchTarget> targets,
  ) async {
    final execution = transfers;
    if (execution == null) return;
    // Inline payloads are outside the byte-observation contract. Unknown is
    // intentional until the original native source reports authenticated I/O.
    await execution.begin(id, 0);
    transferTargets.putIfAbsent(id, () => List.unmodifiable(targets));
    startTransferProgressSampling();
  }

  void startTransferProgressSampling() {
    final execution = transfers;
    if (execution == null ||
        execution.identifiers.isEmpty ||
        !store.supportsOutboundByteProgress) {
      return;
    }
    transferProgressTimer ??= Timer.periodic(const Duration(seconds: 1), (_) {
      if (execution.identifiers.isEmpty) {
        transferTargets.clear();
        transferProgressTimer?.cancel();
        transferProgressTimer = null;
        return;
      }
      if (closing || executionPaused || transferProgress != null) return;
      transferProgress = sampleTransferProgress().whenComplete(
        () => transferProgress = null,
      );
    });
  }

  Future<void> sampleTransferProgress() async {
    if (!store.supportsOutboundByteProgress) return;
    try {
      for (final entry in transferTargets.entries.toList()) {
        if (!transfers!.identifiers.contains(entry.key)) {
          transferTargets.remove(entry.key);
          continue;
        }
        await transfers!.reportObservedBytes(entry.key, [
          for (final target in entry.value)
            store.outboundByteProgress(
              entry.key,
              target.deviceId,
              target.installationId,
            ),
        ]);
      }
    } catch (_) {
      // Missing telemetry, including a lease finishing during channel delivery,
      // does not become a failed transfer or a new network retry.
    }
  }

  Map<String, bool> settledTransfers() {
    final terminal = <String, bool>{};
    for (final id in transfers!.identifiers) {
      final plan = store.dispatchPlan(id);
      if (plan == null) {
        if (!store.reconcile(id)) terminal[id] = false;
        continue;
      }
      final states = [
        for (final t in plan.targets) store.progress(id, t.deviceId),
      ];
      if (states.isNotEmpty &&
          states.every(
            (p) =>
                p != null &&
                (p.cancelled || p.stage == NativeBatchStage.applied),
          )) {
        terminal[id] = states.every((p) => !p!.cancelled);
      }
    }
    return terminal;
  }

  Future<void> reconcileTransferExecution() async {
    if (closing || reconcilingTransfers || transfers == null) return;
    reconcilingTransfers = true;
    try {
      // Pending status is a read, not a network wake. In particular, do not
      // pause/resume the dispatcher when the SDK returned retryAfterMs=-1.
      if (settledTransfers().isEmpty) return;
      await withCenter(() async {
        final terminal = settledTransfers();
        if (terminal.isEmpty) return;
        for (final entry in terminal.entries) {
          await transfers!.finish(entry.key, success: entry.value);
          transferTargets.remove(entry.key);
        }
      }, centerOperation: false);
      errors.remove('execution');
    } catch (_) {
      if (!closing) errors['execution'] = '后台执行保护等待原任务对账';
    } finally {
      reconcilingTransfers = false;
    }
  }

  static const _traceFiles = bool.fromEnvironment('NOTE_TRACE_FILE_DISPATCH');

  // Correlate a test tap with the native turns without logging any payload,
  // filename, request ID or recipient identity.
  static void _fileTrace(String stage) {
    if (_traceFiles) {
      debugPrint(
        'NoteFileTrace ${DateTime.now().millisecondsSinceEpoch} $stage',
      );
    }
  }

  List<NoteFileTransfer> fileTransfers() =>
      noteFileTransferSnapshots(store, labels: fileLabels, index: outbound);
  NoteFileTransfer? fileTransfer(String id) {
    if (!id.startsWith('note-export_')) return null;
    // Only a definite native NO_CONTENT permits the UI to retry an uncertain
    // admission. Recovery errors stay errors; they never authorize a new send.
    if (!store.reconcile(id)) return null;
    return noteFileTransferSnapshot(store, id, labels: fileLabels);
  }

  Future<NoteFileTransfer> submitFile(NoteFileSubmission args) =>
      _management.run(() => _admitFile(args));
  Future<NoteFileTransfer> _admitFile(NoteFileSubmission args) async {
    if (executionPaused || closing || draining) throw StateError('发送等待前台执行机会');
    if (!core.supportsFileTransfer) throw UnsupportedError('当前SDK尚无普通文件接口');
    final recipient = args.recipient;
    final requestId = args.requestId;
    fileLabels[recipient.key] = recipient;
    _fileTrace('admit');
    final target = NativeDispatchTarget(
      deviceId: recipient.deviceId,
      applicationId: recipient.applicationId,
      installationId: recipient.installationId,
      spaceId: nativeFileInboxSpace,
    );
    if (transfers != null) await protectTransfer(requestId, [target]);
    _fileTrace('protected');
    final accepted =
        await NoteFileOutbox(
          store: store,
          stagingDirectory: Directory('$root/export-staging'),
        ).submit(
          requestId: requestId,
          bytes: args.bytes,
          filename: args.filename,
          mimeType: args.mimeType,
          plan: NativeDispatchPlan(
            instanceId: profile.instanceId,
            groupId: group,
            service: 'fileTransfer',
            targets: [target],
          ),
        );
    if (accepted) {
      _fileTrace('queued');
      await _offerFile(requestId);
      return noteFileTransferSnapshot(store, requestId, labels: fileLabels)!;
    }
    return NoteFileTransfer(
      requestId: requestId,
      recipient: recipient,
      stage: NoteFileDeliveryStage.recovery,
    );
  }

  Future<void> _offerFile(String requestId) async {
    try {
      await _prepareSources();
      _fileTrace('sources-ready');
      if (bindings.isEmpty) {
        _retry();
        return;
      }
      _dispatcher().fileReady(requestId);
    } catch (_) {
      _retry();
    }
  }

  Future<void> cancelFile(String requestId) => withCenter(() async {
    if (!requestId.startsWith('note-export_') ||
        store.dispatchPlan(requestId)?.service != 'fileTransfer') {
      throw StateError('原文件发送任务不存在');
    }
    store.cancel(requestId);
    await updateScopes();
  }, centerOperation: false);
  Future<void> close() {
    return closingFuture ??= _close().catchError((
      Object error,
      StackTrace stack,
    ) {
      // Share the in-flight drain, but permit a later request to retry only the
      // resources whose close did not complete.
      closingFuture = null;
      Error.throwWithStackTrace(error, stack);
    });
  }

  Future<void> _close() async {
    closing = true;
    beginDrain();
    transferProgressTimer?.cancel();
    transferProgressTimer = null;
    await transferProgress;
    await _management.settled;
    await _drainObjectSends();
    await objects?.close();
    objects = null;
    await _stopDispatch();
    await _closeSources();
    await transfers?.finishAfterDrain();
    if (hasStore) {
      if (cancelOnClose) {
        // No new work can be admitted after the drain. A fixed high-water
        // mark excludes the cancellation records appended by this loop.
        final through = store.metadataSequence;
        var after = 0;
        while (true) {
          final page = store.recoveryOutbound(
            afterSequence: after,
            throughSequence: through,
            scanLimit: 256,
          );
          for (final batch in page.entries) {
            store.cancel(batch.batchId);
          }
          if (!page.hasMore) break;
          after = page.nextSequence;
        }
      }
      store.close();
      hasStore = false;
    }
  }
}

bool isNoteSyncConnectionError(Object error) =>
    error is GlobalSendNativeException &&
    const {
      NativeCallStatus.networkError,
      NativeCallStatus.tlsError,
      NativeCallStatus.protocolError,
      NativeCallStatus.deadlineExceeded,
    }.contains(error.callStatus);

// Outgoing files need a byte source, not an incoming notebook listener.
class _Binding {
  _Binding(this.owner, this.address);
  final _Session owner;
  final String address;
  NativeWindowsBatchListener? windows;
  NativeAppleBatchListener? apple;
  _AttachmentExecutor? worker;
  int? androidId;
  NoteAndroidAttachments? android;
  Map<String, List<_AllowedAttachment>>? _scopes;
  bool get failed => android?.failed ?? worker?.failed ?? true;
  Future<void> open() async {
    final bridge = owner.androidTransport;
    if (bridge != null) {
      final b = await bridge.openBinding(
        work: owner.store.createDispatchWork(center: owner.identity.center),
        group: owner.group,
        address: address,
        attachmentPort: owner.sourcePort,
      );
      androidId = b.bindingId;
      owner.sourcePort = b.attachmentPort;
      android = NoteAndroidAttachments(
        bridge,
        b.bindingId,
        (_) => owner._retry(),
      );
      return;
    }
    final NativeBatchAttachmentServiceWork work;
    if (Platform.isIOS) {
      final source = apple = owner.identity.center
          .openAppleBatchAttachmentListener(
            groupId: owner.group,
            bindAddress: address,
            port: owner.sourcePort,
            knownRevoked: owner.denied,
          );
      owner.sourcePort = source.port;
      work = source.createAttachmentServiceWork(store: owner.store);
    } else {
      final source = windows = owner.core.openWindowsBatchListener(
        bindAddress: address,
        port: owner.sourcePort,
      );
      owner.sourcePort = source.port;
      work = source.createAttachmentServiceWork(
        center: owner.identity.center,
        store: owner.store,
        groupId: owner.group,
      );
    }
    worker = await _AttachmentExecutor.start(owner, work, owner._retry);
  }

  Future<void> updateScopes(Map<String, List<_AllowedAttachment>> map) async {
    final previous = _scopes;
    if (previous != null &&
        previous.length == map.length &&
        map.entries.every((entry) {
          final targets = previous[entry.key];
          return targets != null &&
              targets.length == entry.value.length &&
              Iterable<int>.generate(targets.length)
                  .every((i) => targets[i] == entry.value[i]);
        })) {
      // Repeated NEED_ATTACHMENTS reports do not change the grant. Do not
      // queue an acknowledgement behind the very download being served.
      return;
    }
    if (android case final sources?) {
      await sources.update([
        for (final entry in map.entries)
          for (final target in entry.value)
            {
              'batchId': entry.key,
              'deviceId': target.device,
              'applicationId': target.app,
              'installationId': target.install,
              'spaceId': target.space,
            },
      ]);
      _scopes = map;
      return;
    }

    await worker!.send(map);
    _scopes = map;
  }

  Future<void> close() async {
    await android?.close();
    if (androidId != null) {
      await owner.androidTransport!.closeBinding(androidId!);
      androidId = null;
    }
    await worker?.stop();
    apple?.close();
    windows?.close();
  }
}
