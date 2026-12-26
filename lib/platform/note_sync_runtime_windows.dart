import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/services.dart';

import '../core/models.dart' show newId;
import '../data/note_sync_profile.dart';
import 'native_sync_sdk.dart';
import 'note_sync_profile_store.dart';
import 'note_sync_runtime_identity.dart';
import 'note_sync_keystore_identity.dart'
    show NoteSyncIdentityError, NoteSyncKeyAbsent;
import 'note_sync_android_identity_bridge.dart';
import 'note_sync_android_transport_bridge.dart';
import 'note_sync_business_port.dart';
import 'note_sync_delivery_errors.dart';
import 'note_sync_dispatch_wakeup.dart';
import 'note_file_dispatch_wakeup.dart';
import 'note_sync_discovery.dart';
import 'note_sync_addresses.dart';
import 'note_sync_directory_audience.dart';
import 'note_sync_windows_receiver.dart';
import 'note_sync_outbox.dart';
import 'note_sync_outbound_index.dart';
import 'note_sync_source_versions.dart';
import 'note_sync_merge_metadata.dart';
import 'note_sync_target_plan.dart';
import 'note_sync_managed_peers.dart';
import 'note_sync_receiver_execution.dart';
import 'note_sync_controller.dart' show noteSyncDirectEvidenceLifetime;
import 'note_sync_relay_page.dart';
import 'note_sync_business.dart';
import '../data/store_contract.dart';
import 'note_sync_content_holds.dart';
import 'note_file_outbox.dart';
import 'note_file_delivery.dart';
import 'note_sync_local_enrollment.dart';
import 'note_sync_apple_transfer_bridge.dart';
import 'note_sync_windows_association.dart';

part 'note_sync_relay.dart';

typedef _DeviceCatalog = ({
  List<Map<String, dynamic>> notes,
  List<Map<String, dynamic>> files,
});

const _ioTimeout = 5000;
// Windows tries addresses serially. Give a stale first address a short TCP
// probe, without shortening TLS or the transfer on an established socket.
const _firstFileConnectMs = 150;
const _catalog = 'library-conflicts';

const _app = NoteSyncProfile.applicationId;
const _space = NoteSyncProfile.spaceId;

Uint8List _bytes(String text) => Uint8List.fromList(utf8.encode(text));

/// One actor owns the SDK identity. No repository or business writer is opened.
/// Enrollment secrets live only in the received configure request.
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
      throw UnsupportedError('当前平台尚无同步运行时');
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
    var targets = <Map<String, dynamic>>[];
    final targetsFile = File('$root/targets.json');
    final managedPeers = NoteManagedPeers(File('$root/managed-peers.json'));
    await managedPeers.load();
    if (await targetsFile.exists()) {
      targets = (jsonDecode(await targetsFile.readAsString()) as List)
          .map((v) => Map<String, dynamic>.from(v as Map))
          .toList();
    }
    Future<void> saveTargets(List<Map<String, dynamic>> next) async {
      final staged = File('$root/${newId('targets-stage')}.json');
      try {
        await staged.writeAsString(
          jsonEncode(next),
          encoding: utf8,
          flush: true,
        );
        await staged.rename(targetsFile.path);
      } finally {
        if (await staged.exists()) await staged.delete();
      }
      targets = next;
    }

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
    Map<String, dynamic> publicIdentity() =>
        Map<String, dynamic>.of(identitySnapshot);

    String group() {
      final group = identitySnapshot['groupId'] as String?;
      if (group == null) throw StateError('请先登记同步安装');
      return group;
    }

    // Both views come from the same authenticated, paginated catalogue.
    // Retain file capabilities, not just Note installations, on the first read.
    Future<_DeviceCatalog> readCatalog() async {
      await identity!.refresh();
      refreshPublicIdentity();
      final rows = <Map<String, dynamic>>[];
      final recipients = <Map<String, dynamic>>[];
      String? after;
      do {
        final page = jsonDecode(
          utf8.decode(
            identity!.center.listDeviceCatalogPage(group(), after: after ?? ''),
          ),
        ) as Map;
        for (final raw in page['installations'] as List) {
          final row = Map<String, dynamic>.from(raw as Map);
          if (row['deviceId'] == identitySnapshot['deviceId']) {
            localDeviceName = row['name'] as String?;
          }
          if (row['applicationId'] == _app) {
            if (row['installationId'] == profile!.installationId) continue;
            rows.add(row);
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
            recipients.add(recipient.toJson());
            session?.fileLabels[recipient.key] = recipient.toJson();
          }
        }
        after = page['nextAfter'] as String?;
      } while (after != null);
      recipients.sort((left, right) {
        final device = (left['name'] as String).compareTo(
          right['name'] as String,
        );
        if (device != 0) return device;
        final deviceId = (left['deviceId'] as String).compareTo(
          right['deviceId'] as String,
        );
        if (deviceId != 0) return deviceId;
        final preferred =
            (left['applicationId'] == noteGlobalSendApplicationId ? 0 : 1)
                .compareTo(
                  right['applicationId'] == noteGlobalSendApplicationId ? 0 : 1,
                );
        return preferred != 0
            ? preferred
            : (left['installationId'] as String).compareTo(
                right['installationId'] as String,
              );
      });

      return (notes: rows, files: recipients);
    }

    Future<_DeviceCatalog> catalog() async {
      final active = session;
      return active == null
          ? await readCatalog()
          : active.withCenter(readCatalog);
    }

    // withCenter serializes the directory call and joins it on shutdown.
    // Waiting for its turn must not block a send to an already selected
    // installation, even when the dialog has timed out the refresh.
    Future<void> replyFileRecipients(Object? id, _Session active) async {
      try {
        final listing = await active.withCenter(readCatalog);
        reply.send({'id': id, 'ok': true, 'value': listing.files});
        active.emitStatus();
      } catch (error) {
        reply.send({
          'id': id,
          'ok': false,
          'error': '读取接收设备失败，请刷新重试',
          'busy':
              error is GlobalSendNativeException &&
              error.callStatus == NativeCallStatus.busy,
        });
      }
    }

    void refreshPeers() {
      for (var start = 0; start < targets.length; start += 32) {
        final end = (start + 32).clamp(0, targets.length);
        identity!.center.refreshPeerStatus(
          _bytes(
            jsonEncode({
              'groupId': group(),
              'peers': targets
                  .sublist(start, end)
                  .map(
                    (t) => {
                      'deviceId': t['deviceId'],
                      'applicationId': t['applicationId'],
                      'installationId': t['installationId'],
                    },
                  )
                  .toList(),
            }),
          ),
        );
      }
    }

    void emitStatus() {
      if (draining) return;
      reply.send({
        'event': 'status',
        'value': {
          ...publicIdentity(),
          'targets': targets,
          'managedPeers': managedPeers.rows,
          if (session != null) ...session.status(),
        },
      });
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
        throw StateError('本机安装已绑定原同步中心');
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
        ...publicIdentity(),
      },
    });
    await for (final dynamic raw in requests) {
      final request = raw as Map;
      if (request['op'] == 'file-recipients' && session != null) {
        unawaited(replyFileRecipients(request['id'], session));
        continue;
      }
      final inbox = request['op'] == 'close' ? null : androidTransport;
      var receivesPaused = false;
      try {
        if (inbox != null) {
          await inbox.pauseReceives();
          receivesPaused = true;
        }
        final args = request['args'];
        Object? value;
        if (!noteSyncLocalEnrollmentEnabled &&
            const {
              'localTrustedApps',
              'localScope',
              'localSetScope',
              'localWitness',
            }.contains(request['op'])) {
          throw UnsupportedError('同机自动关联暂不可用，请使用应用加入码');
        }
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
              value = publicIdentity();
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
            value = {
              'id': authorization.id,
              'center': '${profile!.origin}${profile!.prefix}',
            };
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
            value = publicIdentity();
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
            value = publicIdentity();
          case 'associate-local':
            cancelLogin();
            // A join may have committed before an earlier call reported an
            // error. Consult the original center, not a stale UI snapshot.
            if (identity != null && session == null) refreshPublicIdentity();
            if (identitySnapshot['registered'] == true) {
              value = publicIdentity();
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
              value = publicIdentity();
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
              value = publicIdentity();
            } finally {
              // Only the protected pipe and this original executor carry it.
              approval.remove('joinCredential');
            }
          case 'configure':
            cancelLogin();
            final a = Map<String, dynamic>.from(args as Map);
            if (a['mode'] != 'new' &&
                a['mode'] != 'join' &&
                a['mode'] != 'local') {
              throw const FormatException('请选择新设备登记或加入已有设备');
            }
            if (a['mode'] == 'local' &&
                (!noteSyncLocalEnrollmentEnabled || androidIdentity == null)) {
              throw UnsupportedError('同机自动关联暂不可用，请使用应用加入码');
            }
            await prepareIdentity(a['origin'] as String, a['prefix'] as String);
            if (identitySnapshot['registered'] != true) {
              if (a['mode'] == 'new') {
                await identity!.enroll(
                  a['name'] as String,
                  a['secret'] as String,
                );
              } else if (a['mode'] == 'local') {
                await androidIdentity!.joinLocal(
                  centerId: identity!.center.createAndroidCenterWork().centerId,
                  profile: profile!,
                );
              } else {
                await identity!.join(a['secret'] as String);
              }
            }
            if (session == null) {
              refreshPublicIdentity();
            } else {
              await session.withCenter(refreshPublicIdentity);
            }
            value = publicIdentity();
          case 'localTrustedApps':
            if (androidIdentity == null) throw UnsupportedError('当前平台不支持同机加入');
            value = await androidIdentity.localTrustedApps();
          case 'localScope':
          case 'localSetScope':
          case 'localWitness':
            final bridge = androidIdentity;
            final owner = identity;
            final currentProfile = profile;
            if (bridge == null || owner == null || currentProfile == null) {
              throw StateError('同步执行者尚未就绪');
            }
            Future<Object?> localOperation() async {
              final centerId = owner.center.createAndroidCenterWork().centerId;
              if (request['op'] == 'localScope') {
                return bridge.localScope(centerId);
              }
              if (request['op'] == 'localSetScope') {
                await owner.refresh();
                await bridge.setLocalScope(centerId, args as Uint8List);
              } else {
                final state = owner.center.state();
                final device = state.hasRegistration
                    ? utf8.decode(
                        owner.center.copy(NativeCenterField.deviceId) ??
                            (throw StateError('同步设备身份缺失')),
                      )
                    : '';
                await bridge.localWitness(
                  centerId: centerId,
                  requestId: args as int,
                  centerUrl: '${currentProfile.origin}${currentProfile.prefix}',
                  instanceId: currentProfile.instanceId,
                  deviceId: device,
                  hasRegistration: state.hasRegistration,
                );
              }
              return null;
            }
            // Service requests use the exact same management gate as ordinary
            // settings. A witness never acquires a second center or key owner.
            value = session == null
                ? await localOperation()
                : await session.withCenter(
                    localOperation,
                    centerOperation: request['op'] != 'localWitness',
                  );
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
            value = name;
          case 'catalog':
            final listing = await catalog();
            value = {
              'groupId': group(),
              'installations': listing.notes,
              'fileRecipients': listing.files,
            };
          case 'account-authorizations':
            value = await session!.withCenter(() async {
              await identity!.refresh();
              final center = identity!.center;
              final rows = <Map<String, Object>>[];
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
                  rows.add({
                    'deviceId': entry.deviceId,
                    'installationId': entry.installationId,
                    'applicationId': page.applicationId,
                    'name': entry.name,
                    'platform': entry.platform,
                    'createdAt': entry.createdAt,
                    'lastActiveAt': ?entry.lastActiveAt,
                    'current': entry.current,
                    'canRevoke': entry.canRevoke,
                  });
                }
                final next = page.nextAfter;
                if (next == null || next.isEmpty) break;
                page = center.accountAuthorizations(
                  after: next,
                  includeActivity: true,
                );
              }
              return {'username': username, 'installations': rows};
            }, trackSyncError: false);
          case 'file-selection':
            if (Platform.isWindows && session?.fileDriver == null) {
              session?.driver?.selectingFileTarget(args == true);
            }
          case 'file-recipients':
            throw StateError('请先配置同步身份');
          case 'file-submit':
            if (session == null) throw StateError('请先配置同步身份');
            value = await session.submitFile(
              Map<String, dynamic>.from(args as Map),
            );
          case 'file-transfers':
            value = session?.fileTransfers() ?? <Map<String, dynamic>>[];
          case 'file-transfer':
            value = session?.fileTransfer(args as String);
          case 'file-cancel':
            if (session == null) throw StateError('请先配置同步身份');
            await session.cancelFile(args as String);
            value = null;
          case 'cancel-pending':
            final active = session!;
            final row = args as Map;
            await active.cancelPending(
              target: NativeDispatchTarget(
                deviceId: row['deviceId'] as String,
                applicationId: row['applicationId'] as String,
                installationId: row['installationId'] as String,
                spaceId: row['spaceId'] as String,
              ),
              batchIds: (row['batchIds'] as List).cast<String>(),
              currentTargets: targets,
            );
            value = active.status();
          case 'revoke-app-authorization':
          case 'manage-peer':
            final active = session!;
            final input = args as Map;
            final peer = Map<String, dynamic>.from(input['peer'] as Map);
            final remote = request['op'] == 'revoke-app-authorization';
            final action = remote ? 'remove' : input['action'] as String;
            if (!['remove', 'restore', 'revoke', 'alias'].contains(action)) {
              throw ArgumentError('未知设备操作');
            }
            // Validate before changing the SDK grant or queue.
            for (final key in NoteManagedPeers.fields) {
              if (peer[key] is! String || (peer[key] as String).isEmpty) {
                throw ArgumentError('设备身份不完整');
              }
            }
            if (peer['spaceId'] != _space || peer['applicationId'] != _app) {
              throw ArgumentError('设备不属于本笔记同步空间');
            }
            var revoked = false;
            await active.withCenter(
              () async {
                try {
                  if (action == 'remove') {
                    final confirmed = (input['batchIds'] as List)
                        .cast<String>()
                        .toSet();
                    final queued = active.queuedForPeer(peer);
                    if (!confirmed.containsAll(queued)) {
                      throw StateError('此设备有新增待发任务，请重新确认');
                    }
                    if (remote) {
                      if (peer['installationId'] ==
                          active.profile.installationId) {
                        throw StateError('本机请使用退出同步');
                      }
                      // The route and confirmed queue are stable under this
                      // same gate. A center refusal must not change local state.
                      await identity!.refresh();
                      identity!.center.revokeAppAuthorization(
                        deviceId: peer['deviceId'] as String,
                        installationId: peer['installationId'] as String,
                      );
                      revoked = true;
                      if (managedPeers.removed(peer) && queued.isEmpty) return;
                    }
                    final next = targets
                        .where((row) => !NoteManagedPeers.same(row, peer))
                        .toList();
                    await saveTargets(next);
                    active.selected = List.of(next);
                    await active.revokePeer(peer);
                    cancelQueuedNoteSyncBatches(
                      store: active.store,
                      instanceId: active.profile.instanceId,
                      groupId: active.group,
                      target: NativeDispatchTarget(
                        deviceId: peer['deviceId'] as String,
                        applicationId: peer['applicationId'] as String,
                        installationId: peer['installationId'] as String,
                        spaceId: peer['spaceId'] as String,
                      ),
                      batchIds: confirmed,
                      selected: next,
                    );
                    await managedPeers.update(peer, removed: true);
                    if (active.core.supportsContentHolds) {
                      active.reconcileProtection();
                    }
                    await active.updateScopes();
                  } else if (action == 'revoke') {
                    await active.revokePeer(peer);
                  } else if (action == 'restore') {
                    await managedPeers.update(peer, removed: false);
                  } else {
                    await managedPeers.update(
                      peer,
                      alias: input['alias'] as String,
                    );
                  }
                } catch (_) {
                  if (remote && !revoked) rethrow;
                  active.errors['peerManagement'] = '设备操作未全部完成，请重试';
                  if (revoked) {
                    throw StateError('已撤销中心授权，请在本机移除该设备');
                  }
                  rethrow;
                } finally {
                  active.emitStatus();
                  active.driver?.signal(NativeDispatchSignal.reconciled);
                  if ((!remote || revoked) &&
                      (action == 'remove' || action == 'revoke')) {
                    active.schedulePeerPublication();
                  }
                }
              },
              centerOperation: remote,
              trackSyncError: false,
            );
            active.errors.remove('peerManagement');
            value = {
              ...publicIdentity(),
              'targets': targets,
              'managedPeers': managedPeers.rows,
              ...active.status(),
            };
          case 'targets':
            final ids = (args as List).cast<String>().toSet();
            final existing = {
              for (final target in targets)
                target['installationId'] as String: target,
            };
            final hasNew = ids.any((id) => !existing.containsKey(id));
            // Keeping/removing an already selected exact route needs no new
            // catalog approval. A new installation must be verified before
            // publishing any changed local configuration.
            final rows = hasNew
                ? (await catalog()).notes
                : <Map<String, dynamic>>[];
            final selected = selectNoteSyncTargets(ids, targets, rows);
            if (selected.any(managedPeers.removed)) {
              throw StateError('请先恢复已移除的设备');
            }
            await saveTargets(selected);
            try {
              await session?.refresh(targets);
            } catch (_) {
              session?.errors['center'] = '同步状态刷新失败';
            }
            value = targets;
          case 'refresh':
            session?.discovery?.announceNow();
            if (session == null) {
              await identity!.refresh();
              refreshPublicIdentity();
              refreshPeers();
            }
            await session?.refresh(targets, restartReceiver: true);
            value = publicIdentity();
          case 'status':
            value = {
              ...publicIdentity(),
              'targets': targets,
              'managedPeers': managedPeers.rows,
              if (session != null) ...session.status(),
            };
          case 'attach':
            if (identitySnapshot['registered'] != true) {
              throw StateError('请先登记同步安装');
            }
            if (session != null) throw StateError('业务执行者已连接');
            identity!.declareFiles();
            session = await _Session.start(
              core,
              identity!,
              profile!,
              root,
              config['dllPath'] as String? ??
                  (Platform.isAndroid
                      ? 'libglobalsend_sdk.so'
                      : '${File(Platform.resolvedExecutable).parent.path}/globalsend_sdk.dll'),
              config['bindIp'] as String? ?? '0.0.0.0',
              (args as Map)['business'] as SendPort,
              emitStatus,
              refreshPublicIdentity,
              androidTransport,
              drainRequested: () => draining,
              transfers: transfers,
              mobileAuto: args['mobileAuto'] == true,
              testConfig: config,
            );
            if (draining) session.beginDrain();
            try {
              session.isRemovedPeer = managedPeers.removed;
              await session.refresh(targets);
            } catch (_) {
              session.errors['center'] = '同步状态刷新失败';
            }
            if (!draining) session.relay = _RelayInbox(session)..schedule();
            value = {
              'clientId': session.client.clientId,
              'pendingSnapshots': session.startupSnapshots,
            };
            session.startupSnapshots = const [];
          case 'merge-commit':
            await session!.commitMerge(Map<String, Object?>.from(args as Map));
            value = null;
          case 'conflicts':
            value = session?.conflicts() ?? <Map<String, dynamic>>[];
          case 'approve':
            await session!.approve(args as String);
            // Acknowledge the committed grant without scanning the outbox.
            // The directory publication and full status follow asynchronously.
            value = session.grantStatus();
            session.discovery?.announceNow();
            session.schedulePeerPublication();
            session.emitStatus();
          case 'mobile-policy':
            final active = session!;
            await active.withCenter(() async {
              active.mobileAuto = args == true;
              await active.updateNetworkMode();
            }, centerOperation: false);
            value = active.status();
          case 'receive-now':
            final active = session!;
            await active.withCenter(
              active.manualMobileSync,
              centerOperation: false,
            );
            value = active.status();
          case 'approve-sync-relay':
            final active = session!;
            await active.withCenter(() async {
              await active.updateNetworkMode();
              final token = args as int;
              if (active.store.waitingSyncRelay != token) {
                throw StateError('同步任务已变化，请重新查看');
              }
              active.store.approveSyncRelay(token);
              if (active.androidTransport?.mobile.awaitingTap == true) {
                await active.manualMobileSync();
              }
              active.driver?.signal(NativeDispatchSignal.reconciled);
            }, centerOperation: false);
            value = active.status();
          case 'submit':
            final prepared = args is Map ? args['prepared'] : args;
            value = await session!.submit(
              prepared as NoteLibraryPreparedOutgoing,
              targets,
              userInitiated: args is Map && args['userInitiated'] == true,
            );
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
                await session.relay?.pause();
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
            throw UnsupportedError('未知同步操作');
        }
        // A file history poll does not change notebook sync state. Avoid
        // rescanning and publishing that state on every poll or selection.
        if (!const {
          'close',
          'approve',
          'file-transfer',
          'file-transfers',
          'file-selection',
        }.contains(request['op'])) {
          emitStatus();
        }
        reply.send({'id': request['id'], 'ok': true, 'value': value});
        if (request['op'] == 'close') break;
      } catch (error, stack) {
        // Enrollment input and native transport diagnostics may contain secrets.
        if (config['testPublishedIp'] != null &&
            (error is GlobalSendNativeException ||
                error is NativeCenterException)) {
          reply.send({
            'event': 'status',
            'value': {
              'testNativeFailure': {
                'operation': request['op'],
                'status': error is GlobalSendNativeException
                    ? error.status
                    : (error as NativeCenterException).status,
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
                409 when error.status == 21 => '请先将设备管理权转给其他安装，再退出同步',
                403 => '请使用管理此设备的应用修改设备名称',
                404 => '当前同步中心尚不支持此操作',
                _ => '无法完成操作，请检查同步中心连接后重试',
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
                _ => '无法连接同步中心，请重试',
              }
            : null;
        final safe = error is UnsupportedError
            ? error.message
            : error is StateError
            ? error.message
            : error is GlobalSendNativeException
            ? '同步核心操作失败（${error.status}）'
            : error is NativeCenterException
            ? '同步中心操作失败（${error.status}）'
            : error is FormatException
            ? error.message
            : '同步操作未完成；原安装和任务已保留';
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
      } finally {
        if (receivesPaused) inbox!.resumeReceives();
      }
    }
  } catch (error) {
    final status = switch (error) {
      NativeCenterException() => error.callStatus,
      GlobalSendNativeException() => error.callStatus,
      _ => null,
    };
    final message = switch (status) {
      NativeCallStatus.busy => '另一个窗口正在使用同步，请关闭该窗口后重试',
      NativeCallStatus.persistenceError => '无法读取本机同步状态，请检查存储空间和权限',
      NativeCallStatus.authenticationFailed => '无法验证本机同步身份',
      _ when error is NoteSyncIdentityError => error.message,
      _ when error is FormatException => '本机同步配置格式无效',
      _ when error is UnsupportedError => '当前版本缺少所需的同步组件',
      _ => '同步启动失败，请重试',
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

Future<void> _downloadWorker(
  String dll,
  NativeBatchDownloadWork work,
  String groupId,
) => Isolate.run(() {
  final core = loadNoteSyncSdk(
    packagedLibraryPath: Platform.isIOS ? null : dll,
  );
  if (Platform.isIOS) {
    core.runBatchDownloadWork(
      work,
      (peer) => _workDenied(core, work.centerId, groupId, peer),
    );
    return;
  }
  core.runWindowsBatchDownloadWork(
    work,
    (peer) => _workDenied(core, work.centerId, groupId, peer),
  );
});

typedef _AllowedAttachment = ({
  String device,
  String app,
  String install,
  String space,
});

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
    if (row is (SendPort, bool)) {
      final (ack, pause) = row;
      paused = pause;
      if (!pause) {
        resumed?.complete();
        resumed = null;
      }
      ack.send(true);
      return;
    }
    final (SendPort ack, Map<String, List<_AllowedAttachment>> next) = row;
    allowed = next;
    ack.send(true);
  });
  reply.send(controls.sendPort);
  try {
    while (!stopping) {
      if (paused) {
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
  late final outbound = NoteSyncOutboundIndex(store);
  List<Set<String>> startupSnapshots = const [];
  late NoteSyncBusinessClient client;
  NoteSyncDispatchWakeup? driver;
  NoteFileDispatchWakeup? fileDriver;
  _RelayInbox? relay;
  NoteSyncAppleTransferClient? transfers;
  final transferTargets = <String, List<NativeDispatchTarget>>{};
  Timer? transferProgressTimer;
  Future<void>? transferProgress;
  bool executionPaused = false, reconcilingTransfers = false;
  final bindings = <String, _Binding>{};
  final inboundTurns = NoteSyncInboundTurns();
  NoteSyncDiscovery? discovery;
  String discoveryBindings = '';
  int discoveryGeneration = 0, discoveredHintUpdates = 0;
  String? discoveryFailure;
  int sourcePort = 0;
  int testControlPort = 0;
  int testAttachmentPort = 0;
  String? testPublishedIp;
  int discoveryDatagrams = 0;
  NativeDispatchReport? report;
  final _directConnections = <(String, String, String), int>{};
  Timer? _directExpiry;

  void observeDirectPeer(NativeLinkEndpoint peer) {
    if (closing || draining || executionPaused) return;
    _directConnections[(
          peer.deviceId,
          peer.applicationId,
          peer.installationId,
        )] =
        DateTime.now().millisecondsSinceEpoch;
    _expireDirectConnections();
    emitStatus();
  }

  void _expireDirectConnections() {
    _directExpiry?.cancel();
    final now = DateTime.now().millisecondsSinceEpoch;
    final lifetime = noteSyncDirectEvidenceLifetime.inMilliseconds;
    _directConnections.removeWhere(
      (_, observed) => observed > now || now - observed >= lifetime,
    );
    if (_directConnections.isEmpty || closing || draining) return;
    final oldest = _directConnections.values.reduce((a, b) => a < b ? a : b);
    _directExpiry = Timer(Duration(milliseconds: oldest + lifetime - now), () {
      _expireDirectConnections();
      emitStatus();
    });
  }

  final errors = <String, String>{};
  late final _deliveryErrors = NoteSyncDeliveryErrors(errors);
  final _applying = <(String, String)>{};
  final _awaitingProof = <String, List<String>>{};
  int _sent = 0, _received = 0, _downloads = 0;
  void downloading(bool active) {
    _downloads += active ? 1 : -1;
    emitStatus();
  }

  late final sourceVersions = NoteSyncSourceVersions(
    instanceId: profile.instanceId,
    groupId: group,
    spaceId: _space,
  );

  void observeInbound(String address, NoteSyncInboundResult result) {
    if (_applying.remove((result.sourceReplicaId, result.batchId)) &&
        result.receipt != null) {
      _received++;
    }
    _deliveryErrors.observeInbound(address, result);
    emitStatus();
  }

  void startApplying(String source, String batch) {
    if (_applying.add((source, batch))) emitStatus();
  }

  String? get lastError =>
      errors.values.firstOrNull ??
      (identity.declarationPending ? '发送文件能力声明待重试' : null);

  Timer? refreshTimer, addressTimer;
  bool checkingAddresses = false;
  Set<String> observedAddresses = const {};
  final bindingRetry = NoteSyncNetworkRetry();
  final discoveryRetry = NoteSyncNetworkRetry();
  List<Map<String, dynamic>> selected = [];
  bool Function(Map peer) isRemovedPeer = (_) => false;
  int nextPublishAt = 0;
  String publishedAudience = '';
  final fileLabels = <String, Map<String, String>>{};
  final grants = <String, int>{};
  List<Map<String, dynamic>> grantPeers = [];
  bool closing = false;
  bool draining = false;

  void beginDrain() {
    if (draining) return;
    draining = true;
    refreshTimer?.cancel();
    addressTimer?.cancel();
    publicationTimer?.cancel();
    unawaited(driver?.pause());
    unawaited(fileDriver?.pause());
    for (final binding in bindings.values) {
      unawaited(binding.receiving?.pauseAtCheckpoint());
    }
  }

  bool hasStore = false, hasClient = false;
  Future<void>? refreshing;
  Future<void> management = Future<void>.value();
  bool managing = false;
  Future<T> withCenter<T>(
    FutureOr<T> Function() operation, {
    bool centerOperation = true,
    bool trackSyncError = true,
  }) {
    final result = management.catchError((Object _) {}).then((_) async {
      if (closing) throw StateError('同步执行者正在关闭');
      managing = true;
      final inbox = androidTransport;
      var receivesPaused = false;
      try {
        if (inbox != null) {
          await inbox.pauseReceives();
          receivesPaused = true;
        }
        await driver?.pause();
        await fileDriver?.pause();
        if (centerOperation) await relay?.yieldCenter();
        final value = await operation();
        if (centerOperation) onIdentityRefreshed();
        if (centerOperation && trackSyncError) errors.remove('center');
        return value;
      } catch (_) {
        if (centerOperation && trackSyncError) {
          errors['center'] = '同步中心操作未完成';
        }
        rethrow;
      } finally {
        if (receivesPaused) inbox!.resumeReceives();
        managing = false;
        if (!closing && !draining && !executionPaused) {
          fileDriver?.resume();
          driver?.resume();
        }
      }
    });
    management = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return result;
  }

  bool cancelOnClose = false;
  Future<void>? closingFuture;
  Timer? publicationTimer;
  late void Function() onStatus;
  late void Function() onIdentityRefreshed;
  bool statusScheduled = false;
  void emitStatus() {
    if (closing || draining || statusScheduled) return;
    statusScheduled = true;
    Timer.run(() async {
      try {
        if (closing || draining) return;
        final inbox = androidTransport;
        if (inbox == null) {
          onStatus();
        } else {
          await inbox.withReceivesPaused(() {
            if (!closing) onStatus();
          });
        }
        errors.remove('status');
        if (transfers?.identifiers.isNotEmpty == true &&
            !reconcilingTransfers) {
          unawaited(reconcileTransferExecution());
        }
      } catch (_) {
        if (!closing) errors['status'] = '同步状态读取失败';
      } finally {
        statusScheduled = false;
      }
    });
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
    SendPort business,
    void Function() onStatus,
    void Function() onIdentityRefreshed,
    NoteSyncAndroidTransportBridge? androidTransport, {
    required bool Function() drainRequested,
    NoteSyncAppleTransferClient? transfers,
    required bool mobileAuto,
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
          ..onStatus = onStatus
          ..transfers = transfers
          ..onIdentityRefreshed = onIdentityRefreshed;
    s.testControlPort = testConfig['testControlPort'] as int? ?? 0;
    s.testAttachmentPort = testConfig['testAttachmentPort'] as int? ?? 0;
    s.sourcePort = s.testAttachmentPort;
    s.testPublishedIp = testConfig['testPublishedIp'] as String?;
    if (s.testPublishedIp != null &&
        (InternetAddress.tryParse(s.testPublishedIp!)?.type !=
                InternetAddressType.IPv4 ||
            s.testControlPort <= 0 ||
            s.sourcePort <= 0)) {
      throw const FormatException('隔离NAT配置须使用明确的映射端口和本机回环地址');
    }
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
      s.mobileAuto = mobileAuto;
      await s.updateNetworkMode();
      s.client = await NoteSyncBusinessClient.connect(business);
      s.hasClient = true;
      // The drain port cannot see this session until start returns.
      if (drainRequested()) return s;
      await s.reconcileContentProtection();
      if (drainRequested()) return s;
      // Read the already-reconciled holds before any listener can borrow
      // this store. Omit hints on older SDKs without content protection.
      if (core.supportsContentHolds) {
        s.startupSnapshots = s.outbound.pendingSnapshotHolds();
      }
      await s.sourceVersions.restore(s.client, noteSyncSourcePages(s.store));
      if (drainRequested()) return s;
      await s.reconcileBindings();
      if (s.boundAddress == '0.0.0.0') {
        s.addressTimer = Timer.periodic(const Duration(seconds: 3), (_) {
          unawaited(s.checkAddresses());
        });
      }
      s.refreshTimer = Timer.periodic(const Duration(seconds: 60), (_) {
        if (!s.closing && !s.executionPaused && s.refreshing == null) {
          s.refresh(null).catchError((Object _) {
            s.errors['center'] = '同步状态刷新失败';
            s.emitStatus();
          });
        }
      });
      return s;
    } catch (_) {
      // start failure is reported; resources already created remain owned here
      // until their active work has drained.
      await s.close();
      rethrow;
    }
  }

  Future<void> updateScopes() async {
    final map = <String, List<_AllowedAttachment>>{};
    // Don't re-publish the entire delivery history to every attachment
    // listener. A received target may still need bytes; an applied one cannot.
    for (final batch in outbound.pending) {
      final plan = outbound.plan(batch.batchId);
      if (plan == null) continue;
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
    // Each listener has an independent accept loop. Publish the same snapshot
    // to all interfaces in one turn, then wait for every acknowledgement.
    await Future.wait([
      for (final binding in bindings.values)
        if (binding.active) binding.updateScopes(map),
    ]);
  }

  /// Yield admission only after the current bounded native calls drain. Keep
  /// listeners, immutable sources, the journal and its unique owner open.
  Future<void> checkpointExecution() {
    executionPaused = true;
    unawaited(fileDriver?.pause());
    transferProgressTimer?.cancel();
    transferProgressTimer = null;
    publicationTimer?.cancel();
    return withCenter(() async {
      await relay?.pause();
      await discovery?.close();
      discovery = null;
      discoveryBindings = '';
      for (final binding in bindings.values) {
        await binding.receiving?.pauseAtCheckpoint();
        await binding.pauseAttachments(true);
      }
    }, centerOperation: false);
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

  Future<void> resumeExecution() {
    if (!executionPaused) return Future<void>.value();
    return withCenter(() async {
      for (final binding in bindings.values) {
        await binding.pauseAttachments(false);
        // A checkpoint may resume a healthy run, never a fatal receiver.
        if (binding.receiverRunning) {
          binding.receiving?.resumeFromCheckpoint();
        }
      }
      executionPaused = false;
      relay?.schedule();
      startTransferProgressSampling();
      nextPublishAt = 0;
      await reconcileDiscovery();
      schedulePeerPublication();
      // Reuse the native journal's original targets and deadlines.
      driver?.signal(NativeDispatchSignal.reconciled);
    }, centerOperation: false);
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
        final sources = bindings.values.toList();
        try {
          for (final source in sources) {
            await source.pauseAttachments(true);
          }
          for (final entry in terminal.entries) {
            await transfers!.finish(entry.key, success: entry.value);
            transferTargets.remove(entry.key);
          }
        } finally {
          if (!closing && !executionPaused) {
            for (final source in sources) {
              await source.pauseAttachments(false);
            }
          }
        }
      }, centerOperation: false);
      errors.remove('execution');
    } catch (_) {
      if (!closing) errors['execution'] = '后台执行保护等待原任务对账';
    } finally {
      reconcilingTransfers = false;
    }
  }

  Future<void> reconcileMerges() async {
    for (final record
        in store.conflictsList(_catalog)?.conflicts ??
            <NativeConflictRecord>[]) {
      if (record.metadata.state != NativeConflictState.open) continue;
      final saved = await client.mergeCommitMetadata(
        record.metadata.conflictId,
      );
      if (saved == null) continue;
      final pin = await client.acquireEpochPin();
      try {
        if (pin.epoch != saved.commit.businessEpoch) {
          throw const StoreConflictException(message: '资料库代次已改变，需要重新对账');
        }
        reconcileNoteSyncMerge(
          store: store,
          catalogId: _catalog,
          record: record,
          commit: saved.commit,
          revisions: saved.revisions,
        );
      } finally {
        await pin.release();
      }
    }
  }

  Future<void> commitMerge(Map<String, Object?> input) => withCenter(() async {
    // The same admission gate drains bounded inbox calls before metadata CAS.
    await reconcileMerges();
    final records =
        store.conflictsList(_catalog)?.conflicts ?? <NativeConflictRecord>[];
    NativeConflictRecord? selected;
    for (final record in records) {
      if (record.metadata.conflictId == input['conflictId']) selected = record;
    }
    if (selected == null ||
        selected.metadata.objectId != input['objectId'] ||
        selected.metadata.type != 'note-structured' ||
        !selected.metadata.objectId.startsWith('notebook/') ||
        selected.metadata.localRevision != input['localRevision'] ||
        selected.metadata.remoteRevision != input['remoteRevision']) {
      throw StateError('冲突已变化，请重新查看');
    }
    if (selected.metadata.state == NativeConflictState.resolved) {
      if (await client.mergeCommitMetadata(selected.metadata.conflictId) ==
          null) {
        throw StateError('冲突已经解决，请重新查看');
      }
      return;
    }
    await client.commitMerge(input);
    await reconcileMerges();
    await reconcileNoteSyncHeads(store, client, _catalog);
    driver?.signal(NativeDispatchSignal.reconciled);
  }, centerOperation: false);

  Future<void> reconcileContentProtection() async {
    if (!core.supportsContentHolds) return;
    await reconcileMerges();
    final protection = NoteSyncContentHolds(store);
    final retainedContentIds = await reconcileNoteSyncHeads(
      store,
      client,
      _catalog,
    );
    for (final record
        in store.conflictsList(_catalog)?.conflicts ??
            <NativeConflictRecord>[]) {
      protection.conflict(_catalog, record.metadata);
    }
    protection.outbound(retainedContentIds, index: outbound);
  }

  bool mobileAuto = false;

  Future<int> networkPolicy() async =>
      mobileAuto ? -1 : await androidTransport!.mobileNetwork();

  // Called before starting work, before an Android pump, or with the driver
  // paused. CURRENT is only set by a user action, never by a timer or retry.
  Future<void> updateNetworkMode() async {
    final mobile = androidTransport?.mobile;
    if (mobile == null) return;
    final network = await networkPolicy();
    if (closing || !mobile.updateNetwork(network, store.setSyncMode)) return;
    relay?.restart();
    if (hasClient) {
      schedulePeerPublication();
      emitStatus();
    }
  }

  Future<void> manualMobileSync() async {
    await updateNetworkMode();
    final mobile = androidTransport?.mobile;
    if (mobile == null || !mobile.restricted) return;
    status(); // Include tasks recovered from the original provider journal.
    mobile.beginManual(_awaitingProof.keys, store.setSyncMode);
    relay?.restart();
    schedulePeerPublication();
    driver?.signal(NativeDispatchSignal.reconciled);
    emitStatus();
  }

  Future<NativeDispatchReport> pumpAndroid() async {
    await updateNetworkMode();
    return androidTransport!.pump(
      store.createDispatchWork(center: identity.center),
      group,
      sourcePort,
    );
  }

  void reconcileProtection() {
    try {
      // Only explicit cancellation or the original targets' application
      // receipts release task references, never a change in selection.
      NoteSyncContentHolds(store).outbound(const [], index: outbound);
      errors.remove('content-protection');
    } catch (_) {
      errors['content-protection'] = '正文保护等待对账，原正文已保留';
    }
  }

  void startDriver() {
    if (executionPaused) return;
    if (closing || draining || !bindings.values.any((b) => b.active)) return;
    Future<NativeDispatchReport> dispatch(int connectMs) => _dispatchWorker(
      dll,
      store.createDispatchWork(center: identity.center),
      sourcePort,
      group,
      profile.installationId,
      connectMs,
    );
    final bridge = androidTransport;
    final separateFiles = bridge != null
        ? core.abiVersion >= (1 << 16 | 128)
        : Platform.isIOS
        ? core.supportsAppleFileDispatch
        : core.supportsWindowsFileDispatch;
    if (separateFiles) {
      fileDriver = NoteFileDispatchWakeup(
        pump: (id) {
          final work = store.createDispatchWork(center: identity.center);
          return bridge != null
              ? bridge.pumpFile(work, group, sourcePort, id)
              : _dispatchWorker(
                  dll,
                  work,
                  sourcePort,
                  group,
                  profile.installationId,
                  _firstFileConnectMs,
                  id,
                );
        },
        pending: (id) {
          final plan = store.dispatchPlan(id);
          if (plan == null ||
              plan.service != 'fileTransfer' ||
              plan.targets.length != 1) {
            return false;
          }
          final p = store.progress(id, plan.targets.single.deviceId);
          return p != null &&
              !p.cancelled &&
              p.stage != NativeBatchStage.applied;
        },
        release: () {
          if (closing || draining || executionPaused) return;
          driver?.start();
          emitStatus();
        },
      );
    }
    driver = NoteSyncDispatchWakeup(
      // Android's network policy owns PAUSED/CURRENT and may change networks
      // while a worker runs. Only lend AUTO on the other hosts.
      fileMode:
          !separateFiles &&
              androidTransport == null &&
              core.abiVersion >= (1 << 16 | 120)
          ? store.setSyncMode
          : null,
      pump: () =>
          androidTransport != null ? pumpAndroid() : dispatch(_ioTimeout),
      firstFilePump: Platform.isWindows
          ? () => dispatch(_firstFileConnectMs)
          : null,
      signalNative: store.signalDispatch,
      onReport: (r) {
        report = r;
        _deliveryErrors.dispatched(r);
        // Startup reconciles durable receipts before the next dispatch. Avoid
        // starting a full hold scan for a pump that settled during shutdown.
        if (!draining &&
            core.supportsContentHolds &&
            r.attempted &&
            r.transportStatus == 0) {
          if (androidTransport == null) {
            reconcileProtection();
          } else {
            unawaited(
              withCenter(reconcileProtection, centerOperation: false)
                  .catchError((Object _) {
                    if (!closing) {
                      errors['content-protection'] = '正文保护等待对账，原正文已保留';
                    }
                  })
                  .whenComplete(emitStatus),
            );
          }
        }
        emitStatus();
      },
      onError: (_, _) {
        _deliveryErrors.dispatchFailed();
        emitStatus();
      },
    );
    if (managing) {
      unawaited(fileDriver?.pause());
      unawaited(driver!.pause());
    } else {
      driver!.start();
    }
  }

  // Look only at local addresses. A network change wakes the existing SDK
  // dispatcher, without introducing another delivery or retry loop.
  Future<void> checkAddresses() async {
    if (checkingAddresses ||
        closing ||
        draining ||
        executionPaused ||
        managing) {
      return;
    }
    checkingAddresses = true;
    try {
      final bridge = androidTransport;
      if (bridge != null &&
          await networkPolicy() != bridge.mobile.permittedNetwork) {
        await withCenter(() async {
          await updateNetworkMode();
          driver?.signal(NativeDispatchSignal.networkChanged);
        }, centerOperation: false);
      }
      if (closing || draining) return;
      final addresses = await localAddresses();
      if (closing || draining || executionPaused || managing) return;
      final changed =
          addresses.length != observedAddresses.length ||
          !addresses.containsAll(observedAddresses);
      final now = DateTime.now().millisecondsSinceEpoch;
      final retryBindings =
          bindingRetry.due(now) &&
          (addresses.any((address) => !bindings.containsKey(address)) ||
              bindings.values.any(
                (binding) =>
                    !binding.active || binding.attachmentFailed?.call() == true,
              ));
      final retryDiscovery =
          discoveryRetry.due(now) &&
          bindings.values.any((binding) => binding.active) &&
          (discovery?.active != true || discovery?.coversAllInterfaces != true);
      if (changed || retryBindings || retryDiscovery) {
        if (changed) {
          bindingRetry.reset();
          discoveryRetry.reset();
        }
        // Local socket recovery must not wait for an available center. Only
        // a real binding change resets publication, using the same owner.
        final before = bindings.values
            .where((b) => b.active)
            .map((b) => '${b.address}:${b.port}')
            .join(',');
        await withCenter(reconcileBindings, centerOperation: false);
        final after = bindings.values
            .where((b) => b.active)
            .map((b) => '${b.address}:${b.port}')
            .join(',');
        if (changed || before != after) await refresh(null);
      }
    } catch (_) {
      if (!closing) {
        errors['network'] = '网络变化后未能恢复监听';
        emitStatus();
      }
    } finally {
      checkingAddresses = false;
    }
  }

  Future<Set<String>> localAddresses() async {
    return noteSyncLocalAddresses(boundAddress);
  }

  Future<void> reconcileBindings() async {
    if (executionPaused || draining) return;
    final addresses = await localAddresses();
    if (closing || draining) return;
    final addressChanged =
        addresses.length != observedAddresses.length ||
        !addresses.containsAll(observedAddresses);
    observedAddresses = addresses;
    if (addressChanged) {
      _directConnections.clear();
      _directExpiry?.cancel();
      bindingRetry.reset();
      discoveryRetry.reset();
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final changed =
        bindingRetry.due(now) &&
        (bindings.keys.toSet().difference(addresses).isNotEmpty ||
            addresses.difference(bindings.keys.toSet()).isNotEmpty ||
            bindings.values.any(
              (b) => !b.active || b.attachmentFailed?.call() == true,
            ));
    if (!changed) {
      await reconcileDiscovery();
      return;
    }
    // Either dispatcher may be borrowing a source listener. Drain both before
    // retiring any address; persistent batches and plans stay in the SDK store.
    await fileDriver?.close();
    fileDriver = null;
    await driver?.close();
    driver = null;
    for (final entry in bindings.entries.toList()) {
      final binding = entry.value;
      if (!addresses.contains(entry.key) ||
          !binding.active ||
          binding.attachmentFailed?.call() == true) {
        binding.active = false;
        try {
          // BUSY retains this binding for a later bounded opportunity.
          await binding.close();
        } catch (_) {
          bindingRetry.failed(now);
          startDriver();
          rethrow;
        }
        bindings.remove(entry.key);
        errors.remove('attachment:${entry.key}');
        errors.remove('receive:${entry.key}');
        _deliveryErrors.listenerTurn(entry.key, NativeCallStatus.ok);
      }
    }
    if (bindings.isEmpty) sourcePort = testAttachmentPort;
    var failed = false;
    for (final address in addresses) {
      if (draining) return;
      if (bindings.containsKey(address)) continue;
      final binding = _Binding(this, address);
      bindings[address] = binding;
      try {
        await binding.open();
      } catch (_) {
        failed = true;
        binding.active = false;
        errors['network'] = '部分网络地址无法监听';
        try {
          await binding.close();
          bindings.remove(address);
        } catch (_) {}
      }
    }
    if (failed) {
      bindingRetry.failed(now);
    } else {
      bindingRetry.reset();
    }
    if (bindings.values.any((b) => b.active)) errors.remove('network');
    nextPublishAt = 0;
    store.signalDispatch(NativeDispatchSignal.networkChanged);
    startDriver();
    await reconcileDiscovery();
  }

  Future<void> reconcileDiscovery() async {
    if (closing || draining) return;
    final active = [
      for (final address in observedAddresses)
        if (bindings[address]?.active == true) bindings[address]!,
    ];
    final signature = active
        .map((binding) => '${binding.address}:${binding.port}')
        .join(',');
    final now = DateTime.now().millisecondsSinceEpoch;
    if (signature == discoveryBindings &&
        (discovery?.active == true && discovery!.coversAllInterfaces ||
            !discoveryRetry.due(now))) {
      return;
    }
    final generation = ++discoveryGeneration;
    // Only the UDP work is drained here. Center callbacks are managed by this
    // session and must not be awaited while its management gate is held.
    try {
      await discovery?.close();
    } catch (_) {
      discoveryBindings = signature;
      discoveryRetry.failed(now);
      rethrow;
    }
    discovery = null;
    discoveryBindings = signature;
    if (active.isEmpty || draining) return;
    try {
      discovery = await NoteSyncDiscovery.open(
        core: core,
        libraryPath: dll,
        androidTransport: androidTransport,
        interfaceIpv4: active.map((binding) => binding.address).toList(),
        announcement: (address) => withCenter(() async {
          if (closing || draining || generation != discoveryGeneration) {
            return null;
          }
          final binding = bindings[address];
          if (binding?.canReceive != true) return null;
          if (androidTransport case final bridge?) {
            return bridge.announcement(
              store.createDispatchWork(center: identity.center),
              group,
              binding!.port,
            );
          }
          return identity.center.createDiscoveryAnnouncement(
            groupId: group,
            service: 'syncBatch',
            capabilities: ['syncBatch'],
            port: binding!.port,
            signer: identity.keyStore!.sign,
            knownRevoked: denied,
          );
        }, centerOperation: false),
        onDatagram: (packet) => withCenter(() {
          if (closing || draining || generation != discoveryGeneration) return;
          discoveryDatagrams++;
          if (identity.center.receiveDiscovery(
            groupId: group,
            actualSourceIp: packet.actualSourceIp,
            datagram: packet.bytes,
            knownRevoked: denied,
          )) {
            discoveredHintUpdates++;
            discoveryFailure = null;
            discovery?.peerSeen(packet.actualSourceIp);
            driver?.signal(NativeDispatchSignal.networkChanged);
            emitStatus();
          }
        }, centerOperation: false),
        onError: (error, _) {
          if (closing || generation != discoveryGeneration) return;
          discoveryFailure = '${error.runtimeType}: $error';
          emitStatus();
        },
      );
      if (discovery!.active) discoveryFailure = null;
      if (discovery!.active && discovery!.coversAllInterfaces) {
        discoveryRetry.reset();
      } else {
        discoveryRetry.failed(now);
      }
    } catch (error) {
      // Discovery is an address hint. Existing center/cache/TLS paths and
      // original queued targets remain usable when multicast cannot be bound.
      discoveryFailure = '${error.runtimeType}: $error';
      discoveryRetry.failed(now);
    }
    emitStatus();
  }

  Future<void> refresh(
    List<Map<String, dynamic>>? targets, {
    bool restartReceiver = false,
  }) {
    if (draining || executionPaused) return Future<void>.value();
    final previous = refreshing ?? Future<void>.value();
    final next = previous
        .catchError((Object _) {})
        .then(
          (_) => withCenter(
            () =>
                _refresh(targets ?? selected, restartReceiver: restartReceiver),
          ),
        );
    refreshing = next;
    return next.whenComplete(() {
      if (identical(refreshing, next)) refreshing = null;
    });
  }

  Future<void> _refresh(
    List<Map<String, dynamic>> targets, {
    required bool restartReceiver,
  }) async {
    if (closing || draining) return;
    await reconcileContentProtection();
    if (draining) return;
    if (jsonEncode(selected) != jsonEncode(targets)) nextPublishAt = 0;
    selected = List.of(targets);
    await reconcileBindings();
    if (draining) return;
    // A peer may be available again after unlocking even when this device's
    // address hasn't changed. Retry the original routes on foreground/manual
    // refresh without waiting for the previous directory backoff to expire.
    if (restartReceiver) {
      driver?.signal(NativeDispatchSignal.networkChanged);
    }
    await updateScopes();
    if (closing || draining) return;
    // Resume local delivery even when the center is unreachable after unlock.
    var restarted = false;
    if (!closing && !draining) {
      for (final binding in bindings.values.where((b) => b.active)) {
        binding.receiving?.requestBusinessOpportunity();
        if (restartReceiver && !binding.receiverRunning) {
          errors.remove('receive:${binding.address}');
          binding.receiving?.resumeFromCheckpoint();
          binding.receiverRunning = true;
          restarted = true;
        }
      }
    }
    if (draining) return;
    if (restarted) {
      // Reopen only the discovery opportunity, so the restored listener is
      // announced immediately instead of waiting for the periodic UDP turn.
      discoveryBindings = '';
      await reconcileDiscovery();
    }
    if (closing || draining) return;
    await identity.refresh();
    if (draining) return;
    final peers = <String, Map<String, String>>{};
    void add(String device, String app, String install) {
      peers['$device/$app/$install'] = {
        'deviceId': device,
        'applicationId': app,
        'installationId': install,
      };
    }

    for (final t in selected) {
      add(
        t['deviceId'] as String,
        t['applicationId'] as String,
        t['installationId'] as String,
      );
    }
    for (final grant in directorySources()) {
      final sender = grant.sender;
      add(sender.deviceId, sender.applicationId, sender.installationId);
    }
    for (final page in noteSyncSourcePages(store)) {
      for (final source in page) {
        add(source.deviceId, source.applicationId, source.installationId);
      }
    }
    for (final batch in outbound.pending) {
      for (final target
          in outbound.plan(batch.batchId)?.targets ??
              <NativeDispatchTarget>[]) {
        add(target.deviceId, target.applicationId, target.installationId);
      }
    }
    final list = peers.values.toList();
    for (var i = 0; i < list.length; i += 32) {
      identity.center.refreshPeerStatus(
        _bytes(
          jsonEncode({
            'groupId': group,
            'peers': list.sublist(i, (i + 32).clamp(0, list.length)),
          }),
        ),
      );
    }
    publishSyncDirectory();
    errors.remove('peerPublication');
    driver?.signal(NativeDispatchSignal.authorizationChanged);
    emitStatus();
  }

  List<NativeBatchWriteGrant> directorySources() =>
      readNoteSyncDirectorySources(
        readPage: (after) => identity.center.listBatchWriteGrants(
          store: store,
          groupId: group,
          knownRevoked: denied,
          after: after,
        ),
        applicationId: _app,
        installationId: profile.installationId,
        nowMs: DateTime.now().millisecondsSinceEpoch,
        denied: denied,
      );

  void publishSyncDirectory() {
    final sources = directorySources();
    grantPeers = [
      for (final grant in sources)
        {
          'deviceId': grant.sender.deviceId,
          'applicationId': grant.sender.applicationId,
          'installationId': grant.sender.installationId,
          'spaceId': _space,
          'name': '',
          'platform': '',
        },
    ];
    grants
      ..clear()
      ..addEntries(
        sources.map(
          (grant) =>
              MapEntry(grant.sender.installationId, grant.state.expiresAtMs),
        ),
      );
    final audience = noteSyncDirectoryAudience(
      outgoingDevices: selected.map((target) => target['deviceId'] as String),
      inboundSources: sources,
    );
    final addresses = [
      for (final binding in [
        for (final address in observedAddresses)
          if (bindings[address]?.canReceive == true) bindings[address]!,
      ].take(8))
        {'ip': testPublishedIp ?? binding.address, 'port': binding.port},
    ];
    final sorted = audience.toList()..sort();
    final signature = jsonEncode([sorted, addresses]);
    if (signature != publishedAudience) nextPublishAt = 0;
    if (audience.isEmpty || addresses.isEmpty) {
      publicationTimer?.cancel();
      identity.center.withdrawDirectory(group, service: 'syncBatch');
      publishedAudience = '';
      return;
    }
    if (DateTime.now().millisecondsSinceEpoch >= nextPublishAt) {
      if (addresses.isNotEmpty) {
        final result = identity.center.publishDirectory(
          _bytes(
            jsonEncode({
              'groupId': group,
              'audience': audience.toList(),
              'addresses': addresses,
              'service': 'syncBatch',
              'capabilities': ['syncBatch'],
            }),
          ),
        );
        // The actual publication response determines the next renewal.
        final expiry = result;
        publishedAudience = signature;
        final now = DateTime.now().millisecondsSinceEpoch;
        nextPublishAt = now + ((expiry - now) ~/ 2).clamp(1, 2147483647);
        for (final source in sources) {
          final until = source.state.expiresAtMs;
          if (until > now && until < nextPublishAt) nextPublishAt = until;
        }
        // Renew only the listener lease. A full refresh also scans retained
        // revisions, updates all peers and wakes deferred editor applications.
        // Those already have their own foreground and periodic opportunities.
        schedulePeerPublication(
          delay: Duration(milliseconds: nextPublishAt - now),
        );
      }
    }
  }

  Future<void> approve(String installation) =>
      withCenter(() => _approve(installation));
  Future<void> _approve(String installation) async {
    await identity.refresh();
    final page = identity.center.openDirectoryPage(group, service: 'syncBatch');
    try {
      final directory = jsonDecode(utf8.decode(page.copyJson())) as Map;
      NativeLinkEndpoint? peer;
      int? expiry;
      for (final d in directory['devices'] as List) {
        for (final i in (d as Map)['installations'] as List) {
          if ((i as Map)['installationId'] == installation &&
              i['applicationId'] == _app) {
            peer = NativeLinkEndpoint(
              deviceId: d['deviceId'] as String,
              applicationId: _app,
              installationId: installation,
            );
            expiry =
                (jsonDecode((i['credential'] as Map)['payload'] as String)
                        as Map)['expiresAt']
                    as int;
          }
        }
      }
      if (peer == null || expiry == null) {
        throw StateError('还没收到对方的连接信息。请在对方的「同步」里勾选本机，再试一次。');
      }
      if (isRemovedPeer({
        'deviceId': peer.deviceId,
        'applicationId': peer.applicationId,
        'installationId': installation,
        'spaceId': _space,
      })) {
        throw StateError('请先恢复已移除的设备');
      }
      final old = identity.center.getBatchWriteGrant(
        groupId: group,
        store: store,
        subject: peer,
        knownRevoked: denied,
      );
      page.approveListedBatchWrite(
        installationId: installation,
        store: store,
        expiresAtMs: expiry,
        expectedVersion: old?.version ?? (generation: 0, revision: 0),
        knownRevoked: denied,
      );
      grants[installation] = expiry;
      final row = <String, dynamic>{
        'deviceId': peer.deviceId,
        'applicationId': peer.applicationId,
        'installationId': installation,
        'spaceId': _space,
        'name': '',
        'platform': '',
      };
      grantPeers.removeWhere((old) => NoteManagedPeers.same(old, row));
      grantPeers.add(row);
      driver?.signal(NativeDispatchSignal.authorizationChanged);
    } finally {
      page.close();
      emitStatus();
    }
  }

  Map<String, dynamic> grantStatus() => {
    'grantPeers': grantPeers,
    'grants': [
      for (final e in grants.entries)
        {'installationId': e.key, 'expiresAtMs': e.value},
    ],
  };

  Future<Map<String, dynamic>> submit(
    NoteLibraryPreparedOutgoing prepared,
    List<Map<String, dynamic>> targets, {
    bool userInitiated = false,
  }) => withCenter(
    () => _submit(prepared, targets, userInitiated),
    centerOperation: false,
  );
  Future<Map<String, dynamic>> _submit(
    NoteLibraryPreparedOutgoing prepared,
    List<Map<String, dynamic>> targets,
    bool userInitiated,
  ) async {
    if (executionPaused) throw StateError('同步等待前台执行机会');
    if (targets.isEmpty) throw StateError('请先选择目标');
    if (targets.any(isRemovedPeer)) throw StateError('请先恢复已移除的设备');
    sourceVersions.useEpoch(prepared.businessEpoch);
    final outbox = NoteSyncOutbox(
      index: outbound,
      receivedFrom: sourceVersions.forTarget,
      sdk: core,
      store: store,
      stagingDirectory: Directory('$root/staging'),
    );
    final batchIds = <String>[];
    for (final routes in partitionNoteSyncTargets(targets)) {
      final plan = NativeDispatchPlan(
        instanceId: profile.instanceId,
        groupId: group,
        targets: routes,
      );
      for (final part in await outbox.deliveryParts(prepared, plan)) {
        final result = await outbox.submit(
          part,
          plan,
          beforeAdmission: userInitiated && transfers != null
              ? (id, _) => protectTransfer(id, routes)
              : null,
        );
        if (result.batchId == null) continue;
        final id = result.batchId!;
        batchIds.add(id);
        // Reselecting part of a cancelled batch admits only those destinations.
        final accepted = outbound.plan(id)!.targets;
        _awaitingProof[id] = [for (final t in accepted) t.deviceId];
        if (transferTargets.containsKey(id)) transferTargets[id] = accepted;
        // Publish authorization for each accepted task even if a later group
        // fails. The accepted original plans remain in the native journal.
        await updateScopes();
        driver?.signal(NativeDispatchSignal.reconciled);
        emitStatus();
      }
    }
    if (userInitiated && androidTransport != null) await manualMobileSync();
    return {
      'noChanges': batchIds.isEmpty,
      'batchIds': batchIds,
      if (batchIds.isNotEmpty) 'batchId': batchIds.first,
    };
  }

  List<Map<String, dynamic>> fileTransfers() =>
      noteFileTransferSnapshots(store, labels: fileLabels, index: outbound);
  Map<String, dynamic>? fileTransfer(String id) {
    if (!id.startsWith('note-export_')) return null;
    // Only a definite native NO_CONTENT permits the UI to retry an uncertain
    // admission. Recovery errors stay errors; they never authorize a new send.
    if (!store.reconcile(id)) return null;
    return noteFileTransferSnapshot(store, id, labels: fileLabels);
  }

  Future<Map<String, dynamic>> submitFile(Map<String, dynamic> args) {
    // This serial RPC isolate owns the store. Local file admission
    // does not borrow the center or the dispatch worker. In particular, don't
    // wait for an unrelated notebook upload before committing the screenshot.
    if (fileDriver != null || Platform.isWindows) return _admitFile(args);
    return withCenter(() => _admitFile(args), centerOperation: false);
  }

  Future<Map<String, dynamic>> _admitFile(Map<String, dynamic> args) async {
    if (executionPaused || closing || draining) throw StateError('发送等待前台执行机会');
    if (!core.supportsFileTransfer) throw UnsupportedError('当前SDK尚无普通文件接口');
    final recipient = NoteFileRecipient.fromJson(
      Map<String, dynamic>.from(args['recipient'] as Map),
    );
    fileLabels[recipient.key] = recipient.toJson();
    final requestId = args['requestId'] as String;
    await protectTransfer(requestId, [
      NativeDispatchTarget(
        deviceId: recipient.deviceId,
        applicationId: recipient.applicationId,
        installationId: recipient.installationId,
        spaceId: nativeFileInboxSpace,
      ),
    ]);
    final accepted =
        await NoteFileOutbox(
          store: store,
          stagingDirectory: Directory('$root/export-staging'),
        ).submit(
          requestId: requestId,
          bytes: args['bytes'] as Uint8List,
          filename: args['filename'] as String,
          mimeType: args['mimeType'] as String,
          plan: NativeDispatchPlan(
            instanceId: profile.instanceId,
            groupId: group,
            service: 'fileTransfer',
            targets: [
              NativeDispatchTarget(
                deviceId: recipient.deviceId,
                applicationId: recipient.applicationId,
                installationId: recipient.installationId,
                spaceId: nativeFileInboxSpace,
              ),
            ],
          ),
        );
    if (accepted) {
      if (fileDriver != null) {
        await _offerFile(requestId);
      } else if (Platform.isWindows) {
        // Management is drained on close. Only lend the native mode after
        // the active dispatcher settles and the attachment scopes are ready.
        unawaited(
          withCenter(_offerFile, centerOperation: false).catchError((
            Object error,
          ) {
            if (!closing) errors['file-source'] = '附件服务等待恢复，文件已排队';
          }),
        );
      } else {
        await _offerFile();
      }
      return noteFileTransferSnapshot(store, requestId, labels: fileLabels)!;
    }
    return {
      'requestId': requestId,
      'recipient': recipient.toJson(),
      'fileCount': 1,
      'stage': 'recovery',
    };
  }

  Future<void> _offerFile([String? requestId]) async {
    try {
      await updateScopes();
      if (requestId != null && fileDriver != null) {
        fileDriver!.admit(requestId);
      } else {
        driver?.fileAdmitted();
      }
      errors.remove('file-source');
    } catch (_) {
      errors['file-source'] = '附件服务等待恢复，文件已排队';
    }
  }

  Set<String> queuedForPeer(Map peer) {
    final result = <String>{};
    for (final batch in outbound.pending) {
      final plan = outbound.plan(batch.batchId);
      if (plan == null ||
          plan.service != 'syncBatch' ||
          plan.instanceId != profile.instanceId ||
          plan.groupId != group) {
        continue;
      }
      if (!plan.targets.any(
        (t) => NoteManagedPeers.same(peer, {
          'deviceId': t.deviceId,
          'applicationId': t.applicationId,
          'installationId': t.installationId,
          'spaceId': t.spaceId,
        }),
      )) {
        continue;
      }
      final progress = store.progress(
        batch.batchId,
        peer['deviceId'] as String,
      );
      if (progress != null &&
          !progress.cancelled &&
          progress.stage == NativeBatchStage.queued) {
        result.add(batch.batchId);
      }
    }
    return result;
  }

  // Called only inside the existing management turn, never nests withCenter.
  Future<void> revokePeer(Map peer) async {
    if (peer['spaceId'] != _space || peer['applicationId'] != _app) {
      throw ArgumentError('设备不属于本笔记同步空间');
    }
    await relay?.yieldCenter();
    final subject = NativeLinkEndpoint(
      deviceId: peer['deviceId'] as String,
      applicationId: peer['applicationId'] as String,
      installationId: peer['installationId'] as String,
    );
    final old = identity.center.getBatchWriteGrant(
      groupId: group,
      store: store,
      subject: subject,
      knownRevoked: denied,
    );
    if (old != null && !old.revoked) {
      identity.center.revokeBatchWriteGrant(
        groupId: group,
        store: store,
        subject: subject,
        expectedVersion: old.version,
        knownRevoked: denied,
      );
    }
    grants.remove(subject.installationId);
    grantPeers.removeWhere((row) => NoteManagedPeers.same(row, peer));
    emitStatus();
  }

  void schedulePeerPublication({Duration delay = Duration.zero}) {
    if (closing || draining || executionPaused) return;
    publicationTimer?.cancel();
    if (delay == Duration.zero) nextPublishAt = 0;
    publicationTimer = Timer(delay, () async {
      if (closing || draining || executionPaused) return;
      try {
        await withCenter(() async {
          if (draining || executionPaused) return;
          await relay?.yieldCenter();
          if (draining || executionPaused) return;
          nextPublishAt = 0;
          publishSyncDirectory();
        }, centerOperation: false);
        errors.remove('peerPublication');
      } catch (_) {
        if (closing || draining || executionPaused) return;
        nextPublishAt = 0;
        errors['peerPublication'] = '收件地址待重试';
        schedulePeerPublication(delay: const Duration(seconds: 5));
      }
      emitStatus();
    });
  }

  Future<void> cancelPending({
    required NativeDispatchTarget target,
    required List<String> batchIds,
    required List<Map<String, dynamic>> currentTargets,
  }) => withCenter(() async {
    final before = store.metadataSequence;
    var cancelled = 0;
    try {
      cancelled = cancelQueuedNoteSyncBatches(
        store: store,
        instanceId: profile.instanceId,
        groupId: group,
        target: target,
        batchIds: batchIds,
        selected: currentTargets,
      );
    } finally {
      // A multi-batch cancellation may have made progress before an error.
      // Publish the journal's decisions, not the confirmation's original count.
      if (cancelled > 0 || store.metadataSequence != before) {
        emitStatus();
        driver?.signal(NativeDispatchSignal.reconciled);
        if (core.supportsContentHolds) reconcileProtection();
        await updateScopes();
      }
    }
  }, centerOperation: false);

  Future<void> cancelFile(String requestId) => withCenter(() async {
    if (!requestId.startsWith('note-export_') ||
        store.dispatchPlan(requestId)?.service != 'fileTransfer') {
      throw StateError('原文件发送任务不存在');
    }
    store.cancel(requestId);
    await updateScopes();
    driver?.signal(NativeDispatchSignal.reconciled);
  }, centerOperation: false);

  List<Map<String, dynamic>> conflicts() => [
    for (final record
        in store.conflictsList(_catalog)?.conflicts ?? <NativeConflictRecord>[])
      if (record.metadata.state == NativeConflictState.open)
        {
          'conflictId': record.metadata.conflictId,
          'objectId': record.metadata.objectId,
          'type': record.metadata.type,
          'baseRevision': record.metadata.baseRevision,
          'localRevision': record.metadata.localRevision,
          'remoteRevision': record.metadata.remoteRevision,
          'sourceDevice': record.metadata.sourceDevice,
          'timestampMillis': record.metadata.timestampMillis,
        },
  ];
  Map<String, dynamic> status() {
    var pending = 0;
    final stillPending = <String, List<String>>{};
    final steps = _deliveryErrors.trackingDispatch
        ? <NoteDispatchStep>{}
        : null;
    final paused = <String>{};
    final outgoing = <Map<String, dynamic>>[];
    // The SDK chooses one batch and one target. The UI must display the
    // destination from the same snapshot as the token it will approve.
    final relay = store.waitingSyncRelayDetails;
    Map<String, dynamic>? relayDestination;
    for (final batch in outbound.pending) {
      final plan = outbound.plan(batch.batchId);
      if (steps != null && plan != null) {
        if (plan.service == 'syncBatch' &&
            androidTransport?.mobile.allowsBatch(batch.batchId) == false) {
          paused.add(batch.batchId);
        }
        for (final target in batch.targets) {
          if (!target.cancelled && target.stage != NativeBatchStage.applied) {
            steps.add((batch.batchId, target.deviceId, target.stage));
          }
        }
      }
      if (plan?.service == 'fileTransfer') continue;
      pending++;
      if (plan != null) {
        stillPending[batch.batchId] = [
          for (final t in plan.targets) t.deviceId,
        ];
      }
      final targets = <Map<String, dynamic>>[];
      for (final target in plan?.targets ?? <NativeDispatchTarget>[]) {
        final progress = batch.targets
            .where((t) => t.deviceId == target.deviceId)
            .firstOrNull;
        if (relay != null &&
            batch.batchId == relay.batchId &&
            target.deviceId == relay.targetDeviceId &&
            progress != null &&
            !progress.cancelled &&
            progress.stage == NativeBatchStage.queued) {
          relayDestination = {
            'batchId': relay.batchId,
            'deviceId': relay.targetDeviceId,
            'sequence': batch.sequence,
          };
        }
        targets.add({
          'deviceId': target.deviceId,
          'applicationId': target.applicationId,
          'installationId': target.installationId,
          'spaceId': target.spaceId,
          'stage': progress?.stage.name,
          'cancelled': progress?.cancelled,
        });
      }
      outgoing.add({'batchId': batch.batchId, 'targets': targets});
    }
    if (steps != null) _deliveryErrors.reconcileDispatch(steps, paused: paused);
    // Disappearance from pending alone can also mean cancellation.
    for (final entry in _awaitingProof.entries) {
      if (stillPending.containsKey(entry.key) || entry.value.isEmpty) continue;
      if (entry.value.every((device) {
        final p = store.progress(entry.key, device);
        return p != null && !p.cancelled && p.stage == NativeBatchStage.applied;
      })) {
        _sent++;
      }
    }
    _awaitingProof
      ..clear()
      ..addAll(stillPending);
    androidTransport?.mobile.retainPending(stillPending.keys);
    final conflicts = store.conflictsList(_catalog);
    return {
      'incomingCount': _applying.length,
      'receivingAttachments': _downloads > 0,
      'sentCount': _sent,
      'receivedCount': _received,
      'attached': true,
      'runtimeReady': bindings.values.any((b) => b.canReceive),
      'boundAddresses': [
        for (final b in bindings.values.where((b) => b.canReceive)) b.address,
      ],
      'sourcePort': sourcePort,
      'boundEndpoints': [
        for (final b in bindings.values.where((b) => b.canReceive))
          {'address': b.address, 'port': b.port},
      ],
      'waitingNetwork': !bindings.values.any((b) => b.active),
      'directConnections': [
        if (!executionPaused)
          for (final entry in _directConnections.entries)
            {
              'deviceId': entry.key.$1,
              'applicationId': entry.key.$2,
              'installationId': entry.key.$3,
              'spaceId': _space,
              'observedAtMs': entry.value,
            },
      ],
      'localDiscovery': {
        'active': discovery?.active == true,
        'hintUpdates': discoveredHintUpdates,
        'datagrams': discoveryDatagrams,
        'lastError': discoveryFailure,
      },
      if (report case final result?)
        'dispatchReport': {
          'attempted': result.attempted,
          'transportStatus': result.transportStatus,
          'peerStatus': result.peerStatus,
          'directoryCacheStatus': result.directoryCacheStatus,
          'retryAfterMs': result.retryAfterMs,
          'waitingAuthorization': result.waitingAuthorization,
        },
      'errors': Map<String, String>.of(errors),
      'pendingCount': pending,
      'waitingMobile':
          pending > 0 && androidTransport?.mobile.awaitingTap == true,
      'waitingSyncRelay': relayDestination == null ? null : relay!.token,
      'relayDestination': relayDestination,
      'outgoing': outgoing,
      // A previous report can refer to a cancelled task or an ordinary file.
      'waitingAuthorization': pending == 0
          ? 0
          : report?.waitingAuthorization ?? 0,
      'waitingRecovery': pending == 0 ? 0 : report?.waitingRecovery ?? 0,
      'conflictSequence': conflicts?.cursor.sequence ?? 0,
      'conflictCount':
          conflicts?.conflicts
              .where((c) => c.metadata.state == NativeConflictState.open)
              .length ??
          0,
      ...grantStatus(),
      'lastError': lastError,
    };
  }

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
    _directExpiry?.cancel();
    _directConnections.clear();
    beginDrain();
    await relay?.close();
    relay = null;
    transferProgressTimer?.cancel();
    transferProgressTimer = null;
    await transferProgress;
    publicationTimer?.cancel();
    refreshTimer?.cancel();
    addressTimer?.cancel();
    discoveryGeneration++;
    await discovery?.close();
    discovery = null;
    await refreshing?.catchError((Object _) {});
    await management;
    Object? failure;
    StackTrace? failureStack;
    Future<void> drain(Future<void> Function() operation) async {
      try {
        await operation();
      } catch (error, stack) {
        failure ??= error;
        failureStack ??= stack;
      }
    }

    await drain(() async {
      await fileDriver?.close();
      fileDriver = null;
      await driver?.close();
      driver = null;
    });
    for (final entry in bindings.entries.toList()) {
      await drain(() async {
        await entry.value.close();
        bindings.remove(entry.key);
      });
    }
    if (failure != null) Error.throwWithStackTrace(failure!, failureStack!);
    await androidTransport?.close();
    if (hasClient) {
      await client.close();
      hasClient = false;
    }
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

class _Binding {
  _Binding(this.owner, this.address);
  final _Session owner;
  final String address;
  late NativeWindowsBatchListener listener, source;
  NativeAppleBatchListener? appleListener, appleSource;
  final _appleListenerHealth = AppleListenerHealth();
  NoteSyncAndroidBinding? androidBinding;
  int get port =>
      androidBinding?.controlPort ?? appleListener?.port ?? listener.port;
  List<Map<String, Object?>> androidAllowed = [];
  bool hasListener = false, hasSource = false, active = false;
  bool receiverRunning = false;
  // Management temporarily pauses native calls while publishing. It must not
  // make a healthy listener disappear; execution/mobile admission is separate.
  bool get canReceive =>
      active &&
      receiverRunning &&
      attachmentFailed?.call() != true &&
      !owner.closing &&
      !owner.executionPaused &&
      owner.androidTransport?.mobile.allowDirect != false;
  NoteSyncReceiverExecution? receiving;
  Future<void> Function()? stopAttachments;
  SendPort? attachmentControl;
  Future<void>? attachmentExited;
  bool Function()? attachmentFailed;
  bool cancelOnClose = false;
  Future<void>? closingFuture;
  void _listenerTurn(NativeCallStatus status) {
    if (active &&
        appleListener != null &&
        _appleListenerHealth.needsRebind(status)) {
      // Do not resume or announce a failed listener on the same IP. Stop
      // admitting turns; normal address reconciliation drains both drivers
      // and closes the borrowed handles before opening a replacement.
      active = false;
      receiverRunning = false;
      unawaited(receiving?.pauseAtCheckpoint());
      owner.schedulePeerPublication();
      owner.emitStatus();
    }
    if (owner._deliveryErrors.listenerTurn(address, status)) {
      if (androidBinding != null) {
        debugPrint('NoteRX listener ${status.name}');
      }
      owner.emitStatus();
    }
  }

  Future<void> _openAndroid() async {
    final bridge = owner.androidTransport!;
    final binding = await bridge.openBinding(
      work: owner.store.createDispatchWork(center: owner.identity.center),
      group: owner.group,
      address: address,
      attachmentPort: owner.sourcePort,
      controlPort: owner.testControlPort,
    );
    androidBinding = binding;
    owner.sourcePort = binding.attachmentPort;
    active = true;
    var stopping = false, failed = false;
    final task = () async {
      try {
        while (!stopping) {
          try {
            await bridge.serveAttachment(binding.bindingId, androidAllowed);
          } on GlobalSendNativeException catch (error) {
            if (!isNoteSyncConnectionError(error)) rethrow;
            // One failed client/idle accept does not retire the source socket.
          }
          await Future<void>.delayed(Duration.zero);
        }
      } catch (error) {
        failed = true;
        owner.errors['attachment:$address'] = owner.testPublishedIp == null
            ? '附件服务已退出'
            : '附件服务已退出：$error';
        owner.schedulePeerPublication();
        owner.emitStatus();
      }
    }();
    stopAttachments = () async {
      stopping = true;
      await task;
    };
    attachmentFailed = () => failed;
    await owner.updateScopes();
    _startReceiving(
      NoteSyncWindowsReceiver(
        sdk: owner.core,
        inboundTurns: owner.inboundTurns,
        store: owner.store,
        center: owner.identity.center,
        androidTransport: bridge,
        androidBindingId: binding.bindingId,
        groupId: owner.group,
        catalogId: _catalog,
        client: owner.client,
        onApplying: owner.startApplying,
        onDownloading: owner.downloading,
        onVerified: owner.sourceVersions.remember,
        onListenerTurn: _listenerTurn,
      ),
    );
  }

  Future<void> open() async {
    if (owner.androidTransport != null) {
      await _openAndroid();
      return;
    }
    final s = this, core = owner.core, identity = owner.identity;
    final dll = owner.dll, group = owner.group;
    if (Platform.isIOS) {
      appleListener = identity.center.openAppleBatchListener(
        groupId: group,
        bindAddress: address,
        port: owner.testControlPort,
        knownRevoked: owner.denied,
      );
      hasListener = true;
      appleSource = identity.center.openAppleBatchAttachmentListener(
        groupId: group,
        bindAddress: address,
        port: owner.sourcePort,
        knownRevoked: owner.denied,
      );
      owner.sourcePort = appleSource!.port;
      hasSource = true;
    } else {
      s.listener = core.openWindowsBatchListener(
        bindAddress: address,
        port: owner.testControlPort,
      );
      s.hasListener = true;
      s.source = core.openWindowsBatchListener(
        bindAddress: address,
        port: owner.sourcePort,
      );
      owner.sourcePort = s.source.port;
      s.hasSource = true;
    }
    final events = ReceivePort(), exited = ReceivePort();
    final ready = Completer<SendPort>(), done = Completer<void>();
    var failed = false;
    final subscription = events.listen((dynamic message) {
      if (message is SendPort && !ready.isCompleted) {
        ready.complete(message);
      } else if (message != true && !owner.draining && !owner.closing) {
        failed = true;
        owner.errors['attachment:$address'] = '附件服务已退出';
        owner.schedulePeerPublication();
        owner.emitStatus();
      }
    });
    final exitSubscription = exited.listen((_) {
      if (!ready.isCompleted) ready.completeError(StateError('附件服务未启动'));
      if (!done.isCompleted) done.complete();
      if (active && !owner.closing) owner.schedulePeerPublication();
    });
    try {
      await Isolate.spawn(
        _attachmentWorker,
        (
          events.sendPort,
          dll,
          appleSource?.createAttachmentServiceWork(store: owner.store) ??
              s.source.createAttachmentServiceWork(
                center: identity.center,
                store: owner.store,
                groupId: group,
              ),
          group,
        ),
        onError: events.sendPort,
        onExit: exited.sendPort,
      );
    } catch (_) {
      await subscription.cancel();
      await exitSubscription.cancel();
      events.close();
      exited.close();
      rethrow;
    }
    Future<void>? stopped;
    s.stopAttachments = () => stopped ??= () async {
      s.attachmentControl?.send('stop');
      await done.future; // Actual isolate exit, not a pre-finally message.
      await subscription.cancel();
      await exitSubscription.cancel();
      events.close();
      exited.close();
    }();
    s.attachmentControl = await ready.future;
    s.attachmentExited = done.future;
    s.attachmentFailed = () => failed || done.isCompleted;
    active = true;
    await owner.updateScopes();
    final receiver = NoteSyncWindowsReceiver(
      sdk: core,
      inboundTurns: owner.inboundTurns,
      store: owner.store,
      center: identity.center,
      listener: appleListener == null ? s.listener : null,
      appleListener: appleListener,
      groupId: group,
      catalogId: _catalog,
      client: owner.client,
      onApplying: owner.startApplying,
      onDownloading: owner.downloading,
      onVerified: owner.sourceVersions.remember,
      onListenerTurn: _listenerTurn,
      admitNextStep: () => !owner.executionPaused && !owner.closing,
    );
    _startReceiving(receiver);
  }

  void _startReceiving(NoteSyncWindowsReceiver receiver) {
    if (owner.draining) return;
    final dll = owner.dll, group = owner.group;
    receiving = NoteSyncReceiverExecution(
      receiver: receiver,
      knownRevoked: owner.denied,
      onDirectPeer: owner.observeDirectPeer,
      runDownload: (work) => _downloadWorker(dll, work, group),
      acceptTimeoutMs: 15,
      ioTimeoutMs: _ioTimeout,
      onResult: (result) => owner.observeInbound(address, result),
      onTransferError: (status) {
        final key = 'receive:$address';
        final message = noteSyncConnectionFailure(status);
        if (owner.errors[key] == message) return;
        if (androidBinding != null) {
          debugPrint('NoteRX transfer ${status.name}');
        }
        owner.errors[key] = message;
        owner.emitStatus();
      },
      onError: (_, _) {
        receiverRunning = false;
        owner._deliveryErrors.listenerTurn(address, NativeCallStatus.ok);
        owner.errors['receive:$address'] = '收件已暂停，请刷新设备后重试';
        owner.schedulePeerPublication();
        owner.emitStatus();
      },
    )..start();
    receiverRunning = true;
    owner.errors.remove('attachment:$address');
  }

  Future<void> updateScopes(Map<String, List<_AllowedAttachment>> map) async {
    if (attachmentFailed?.call() == true) throw StateError('附件服务已退出');
    if (androidBinding != null) {
      androidAllowed = [
        for (final entry in map.entries)
          for (final target in entry.value)
            {
              'batchId': entry.key,
              'deviceId': target.device,
              'applicationId': target.app,
              'installationId': target.install,
              'spaceId': target.space,
            },
      ];
      // A pending accept may predate the export. Install the file grant
      // before advertising its source without restarting that listener.
      await owner.androidTransport!.updateFileScopes(
        androidBinding!.bindingId,
        androidAllowed,
      );
      return;
    }
    final ack = ReceivePort();
    try {
      attachmentControl!.send((ack.sendPort, map));
      await Future.any([
        ack.first,
        attachmentExited!.then((_) => throw StateError('附件服务已退出')),
      ]);
    } finally {
      ack.close();
    }
  }

  Future<void> pauseAttachments(bool paused) async {
    final control = attachmentControl;
    if (control == null) return;
    final ack = ReceivePort();
    try {
      control.send((ack.sendPort, paused));
      await Future.any([
        ack.first,
        attachmentExited!.then((_) => throw StateError('附件服务已退出')),
      ]);
    } finally {
      ack.close();
    }
  }

  Future<void> close() =>
      closingFuture ??= _close().catchError((Object error, StackTrace stack) {
        closingFuture = null;
        Error.throwWithStackTrace(error, stack);
      });
  Future<void> _close() async {
    active = false;
    receiverRunning = false;
    final binding = androidBinding;
    if (binding != null) {
      owner.androidTransport!.retireReceiveBinding(binding.bindingId);
    }
    Object? failure;
    StackTrace? failureStack;
    try {
      await receiving?.close();
      receiving = null;
    } catch (error, stack) {
      failure = error;
      failureStack = stack;
    }
    try {
      await stopAttachments?.call();
      stopAttachments = null;
    } catch (error, stack) {
      failure ??= error;
      failureStack ??= stack;
    }
    if (failure != null) Error.throwWithStackTrace(failure, failureStack!);
    if (androidBinding case final binding?) {
      await owner.androidTransport!.closeBinding(binding.bindingId);
      androidBinding = null;
    }
    if (hasSource) {
      if (appleSource case final apple?) {
        apple.close();
      } else {
        source.close();
      }
      hasSource = false;
    }
    if (hasListener) {
      if (appleListener case final apple?) {
        apple.close();
      } else {
        listener.close();
      }
      hasListener = false;
    }
  }
}
