import 'dart:typed_data';

import 'package:flutter/widgets.dart';

import '../data/note_sync_projection.dart';
import 'note_sync_local_enrollment.dart';
import 'note_file_delivery.dart';

export 'note_sync_local_enrollment.dart';
export 'note_file_delivery.dart';

const noteSyncDirectEvidenceLifetime = Duration(seconds: 15);

enum NoteSyncRouteKind {
  direct,
  relay,
  attachmentUnreachable,
  directAttemptFailed,
}

/// A current constraint or option on an undelivered task, not a past exchange.
enum NoteSyncQueueCondition { servicePaused, relayAvailable }

typedef NoteSyncRouteObservation = ({
  NoteSyncRouteKind kind,
  DateTime observedAt,
});

class NoteLoginRequest {
  const NoteLoginRequest(this.id, this.center);
  final String id;
  final String center;
  String get qrPayload => 'globalsend:pair:$id';
  Uri get browserUrl =>
      Uri.parse('$center/app/').replace(fragment: 'authorize=$id');
}

enum NoteSyncEnrollment { newDevice, existingDevice, sameDevice }

class NoteSyncDevice {
  static String? displayName(String? name, String platform) {
    final label = name?.trim();
    if (label == null || label.isEmpty) return null;
    if (label.toLowerCase() != 'localhost') return label;
    return platform.toLowerCase() == 'android' ? 'Android 手机' : null;
  }

  const NoteSyncDevice({
    required this.deviceId,
    required this.name,
    required this.platform,
    required this.applicationId,
    required this.installationId,
    this.spaceId = 'library',
  });
  factory NoteSyncDevice.fromJson(Map<String, dynamic> row) => NoteSyncDevice(
    deviceId: row['deviceId'] as String,
    name:
        displayName(row['name'] as String?, row['platform'] as String? ?? '') ??
        row['deviceId'] as String,
    platform: row['platform'] as String? ?? '',
    applicationId: row['applicationId'] as String,
    installationId: row['installationId'] as String,
    spaceId: row['spaceId'] as String? ?? 'library',
  );
  final String deviceId, name, platform, applicationId, installationId, spaceId;

  String get platformName => switch (platform.toLowerCase()) {
    'windows' => 'Windows',
    'android' => 'Android',
    'ios' => 'iOS',
    'ipados' => 'iPadOS',
    'macos' || 'mac' => 'macOS',
    'linux' => 'Linux',
    _ => platform,
  };

  (String, String, String, String) get route =>
      (deviceId, applicationId, installationId, spaceId);

  Map<String, String> toJson() => {
    'deviceId': deviceId,
    'name': name,
    'platform': platform,
    'applicationId': applicationId,
    'installationId': installationId,
    'spaceId': spaceId,
  };
}

enum NotePeerAction { alias, revoke, remove, restore }

/// Account scope is application-wide. A locally removed peer can still have
/// an active login, and one device can have multiple Note installations.
class NoteAppAuthorization {
  const NoteAppAuthorization({
    required this.device,
    required this.createdAt,
    this.lastActiveAt,
    required this.current,
    required this.canRevoke,
  });

  final NoteSyncDevice device;
  final DateTime createdAt;
  // Last successful center contact, including background connections.
  // Device registration time is not an activity observation.
  final DateTime? lastActiveAt;
  final bool current, canRevoke;
}

class NoteSyncAccount {
  const NoteSyncAccount({
    required this.username,
    required this.installations,
    required this.session,
  });

  final String username;
  final List<NoteAppAuthorization> installations;
  final Object session;
}

class NoteSyncConflict {
  const NoteSyncConflict({
    required this.id,
    required this.objectId,
    required this.type,
    required this.localRevision,
    required this.remoteRevision,
    required this.sourceDevice,
    required this.timestampMillis,
    this.baseRevision,
  });
  factory NoteSyncConflict.fromJson(Map<String, dynamic> row) =>
      NoteSyncConflict(
        id: row['conflictId'] as String,
        objectId: row['objectId'] as String,
        type: row['type'] as String,
        localRevision: row['localRevision'] as String,
        remoteRevision: row['remoteRevision'] as String,
        sourceDevice: row['sourceDevice'] as String,
        timestampMillis: row['timestampMillis'] as int,
        baseRevision: row['baseRevision'] as String?,
      );
  final String id, objectId, type, localRevision, remoteRevision, sourceDevice;
  final String? baseRevision;
  final int timestampMillis;
}

class NoteSyncVersionFile {
  const NoteSyncVersionFile(this.bytes, this.filename, this.mimeType);
  final Uint8List bytes;
  final String filename, mimeType;
}

class NoteSyncPendingTarget {
  const NoteSyncPendingTarget({
    required this.target,
    this.queuedCount = 0,
    this.receivedCount = 0,
    this.unknownCount = 0,
    this.queuedBatchIds = const [],
    this.session,
  });
  final NoteSyncDevice target;
  final int queuedCount, receivedCount, unknownCount;

  // The confirmation belongs to these exact tasks and this open store.
  // It must never grow to include changes queued while the dialog is open.
  final List<String> queuedBatchIds;
  final Object? session;
}

class _PendingTotals {
  _PendingTotals(this.target);
  final NoteSyncDevice target;
  int queued = 0, received = 0, unknown = 0;
  final batchIds = <String>[];
}

typedef _TargetKey = ({
  String device,
  String app,
  String install,
  String space,
});

/// Projects owned SDK journal facts for display. An applied or cancelled
/// target does not remain pending just because another target is unfinished.
List<NoteSyncPendingTarget> noteSyncPendingTargets(
  Iterable<dynamic> outgoing, {
  required Iterable<NoteSyncDevice> knownDevices,
  Object? session,
}) {
  _TargetKey key(NoteSyncDevice target) => (
    device: target.deviceId,
    app: target.applicationId,
    install: target.installationId,
    space: target.spaceId,
  );
  final labels = {for (final target in knownDevices) key(target): target};
  final pending = <_TargetKey, _PendingTotals>{};
  for (final batch in outgoing) {
    for (final row in (batch as Map)['targets'] as List) {
      final value = row as Map;
      if (value['cancelled'] == true || value['stage'] == 'applied') continue;
      final target = NoteSyncDevice.fromJson(Map<String, dynamic>.from(value));
      final identity = key(target);
      final totals = pending[identity] ??= _PendingTotals(
        labels[identity] ?? target,
      );
      switch (value['stage']) {
        case 'queued':
          totals.queued++;
          if (batch['batchId'] case final String id) totals.batchIds.add(id);
        case 'received':
          totals.received++;
        default:
          totals.unknown++;
      }
    }
  }
  return List.unmodifiable([
    for (final totals in pending.values)
      NoteSyncPendingTarget(
        target: totals.target,
        queuedCount: totals.queued,
        receivedCount: totals.received,
        unknownCount: totals.unknown,
        queuedBatchIds: List.unmodifiable(totals.batchIds),
        session: session,
      ),
  ]);
}

/// Opaque, installation-local SDK permission. Reopening a store invalidates it.
typedef NoteSyncRelayRequest = ({Object session, int token});

/// The sequence is the local journal's batch number, not an authorization.
typedef NoteRelayDestination = ({NoteSyncDevice target, int sequence});

NoteRelayDestination? noteRelayDestination({
  required List<NoteSyncPendingTarget> pending,
  required String batchId,
  required String deviceId,
  required int sequence,
}) {
  final matches = pending.where(
    (row) =>
        row.target.deviceId == deviceId && row.queuedBatchIds.contains(batchId),
  );
  if (matches.length != 1) return null;
  return (target: matches.single.target, sequence: sequence);
}

/// Application-facing state; native handles and credentials stay on the SDK
/// executor. UI commands represent user choices, never transport queue entries.
abstract class NoteSyncController extends ChangeNotifier
    implements NoteFileDeliveryController {
  @override
  bool get supportsFileDelivery => false;

  /// File-capable installations from this session's last completed catalog.
  List<NoteFileRecipient> get cachedFileRecipients => const [];

  @override
  Future<List<NoteFileRecipient>> fileRecipients() =>
      Future.error(UnsupportedError('当前平台尚无文件发送入口'));
  @override
  Future<List<NoteFileTransfer>> fileTransfers() =>
      Future.error(UnsupportedError('当前平台尚无文件发送入口'));
  @override
  Future<NoteFileTransfer?> fileTransfer(String requestId) =>
      Future.error(UnsupportedError('当前平台尚无文件发送入口'));
  @override
  Future<NoteFileTransfer> sendFile({
    required String requestId,
    required NoteFileRecipient recipient,
    required Uint8List bytes,
    required String filename,
    required String mimeType,
  }) => Future.error(UnsupportedError('当前平台尚无文件发送入口'));
  @override
  Future<void> cancelFileTransfer(String requestId) =>
      Future.error(UnsupportedError('当前平台尚无文件发送入口'));
  bool get supportsLocalEnrollment => false;
  Future<List<NoteSyncLocalApp>> localTrustedApps() =>
      Future.error(UnsupportedError('当前平台不支持同机加入'));
  Future<NoteSyncLocalScope> localEnrollmentScope() =>
      Future.error(UnsupportedError('当前平台不支持同机加入'));
  Future<void> setLocalEnrollmentScope(
    NoteSyncLocalScope scope,
    List<NoteSyncLocalApp> approved,
  ) => Future.error(UnsupportedError('当前平台不支持同机加入'));
  bool get supported;
  bool get loading;
  bool get initializationFailed => false;
  bool get busy;
  bool get registered;
  String? get origin;
  String? get deviceId;
  String? get installationId => null;
  bool get supportsAccountManagement => false;
  Future<NoteSyncAccount> accountAuthorizations() =>
      Future.error(UnsupportedError('当前平台不支持账号管理'));
  Future<void> revokeAppAuthorization(
    NoteSyncAccount account,
    NoteAppAuthorization authorization, {
    NoteSyncPendingTarget? pending,
  }) => Future.error(UnsupportedError('当前平台不支持撤销授权'));
  String? get failure;
  List<NoteSyncDevice> get devices;

  /// Last verified exchange or failed attempt for the exact installation.
  NoteSyncRouteObservation? recentRouteFor(NoteSyncDevice device) => null;
  NoteSyncQueueCondition? pendingConditionFor(NoteSyncDevice device) => null;
  List<NoteSyncDevice> get savedPeers => const [];
  List<NoteSyncDevice> get removedDevices => const [];
  String? aliasFor(NoteSyncDevice device) => null;
  String labelFor(NoteSyncDevice device) =>
      aliasFor(device) ??
      (device.name == device.deviceId ? '未命名设备' : device.name);
  String platformFor(NoteSyncDevice device) =>
      labelFor(device).toLowerCase().contains(device.platformName.toLowerCase())
      ? ''
      : device.platformName;
  String describeDevice(NoteSyncDevice device) => [
    labelFor(device),
    if (platformFor(device).isNotEmpty) platformFor(device),
  ].join(' · ');
  Future<void> managePeer(
    NoteSyncDevice device,
    NotePeerAction action, {
    NoteSyncPendingTarget? pending,
    String alias = '',
  }) => throw UnsupportedError('当前平台不支持设备管理');
  List<NoteSyncDevice> get targets;
  List<NoteSyncPendingTarget> get pendingTargets => const [];
  Future<void> cancelPending(NoteSyncPendingTarget pending) =>
      Future.error(UnsupportedError('当前平台不支持取消待发'));
  Set<String> get writableInstallations;
  int get pendingCount;
  NoteSyncRelayRequest? get waitingSyncRelay => null;
  NoteRelayDestination? get relayDestination => null;
  Future<void> approveSyncRelay(NoteSyncRelayRequest request) =>
      Future.error(UnsupportedError('当前平台不支持同步中继'));
  // Session counters advance only on verified application, never cancellation.
  int get incomingCount => 0;
  bool get receivingAttachments => false;
  bool get preparingChanges => false;
  int get sentCount => 0;
  int get receivedCount => 0;
  int get waitingAuthorization;
  int get waitingRecovery;
  bool get waitingMobile => false;
  bool get waitingNetwork => false;
  int get conflictCount;
  // One version can replace another without changing the visible count.
  int get conflictSequence => 0;
  Future<void> initialize();
  String? get deviceName => null;
  Future<void> renameDevice(String name) =>
      Future.error(UnsupportedError('当前平台不支持改名'));
  bool get canExitSync => registered;
  Future<void> exitSync() => Future.error(UnsupportedError('当前平台不支持退出同步'));

  bool get supportsIndependentLogin => false;
  bool get supportsLocalAssociation => false;
  Future<NoteLoginRequest?> beginLogin() =>
      Future.error(UnsupportedError('当前平台暂不支持独立登录'));
  Future<bool> pollLogin(String id) =>
      Future.error(UnsupportedError('当前平台暂不支持独立登录'));
  Future<void> cancelLogin(String id) async {}

  /// Uses the protected local GS approval entry. False is an explicit decline,
  /// not permission to enroll a replacement device or ask for a copied code.
  Future<bool> associateWithLocalGlobalSend() =>
      Future.error(UnsupportedError('当前平台暂无法关联本机 GlobalSend'));

  /// A real app foreground transition is an execution opportunity even when
  /// the last protected task finished while its OS assertion was expiring.
  /// [afterSuspension] distinguishes hidden/paused from a short interruption.
  Future<void> foregroundExecutionOpportunity({
    bool afterSuspension = false,
  }) async {}
  Future<void> configure({
    required String origin,
    required String prefix,
    required NoteSyncEnrollment mode,
    required String name,
    required String secret,
  });
  Future<void> refresh();
  Future<void> setTargets(Set<String> installationIds);
  Future<void> approve(String installationId);
  Future<void> synchronize();
  Future<List<NoteSyncConflict>> listConflicts();
  Future<NoteSyncProjection> readMergeLocal(NoteSyncConflict conflict) =>
      Future.error(UnsupportedError('当前平台不支持笔记合并'));
  Future<void> commitMerge(
    NoteSyncConflict conflict, {
    required NoteSyncProjection expectedLocal,
    required NoteSyncProjection merged,
  }) => Future.error(UnsupportedError('当前平台不支持笔记合并'));
  Future<NoteSyncVersionFile> exportVersion(String contentId);
  Future<void> close();
}

class NoteSyncScope extends InheritedNotifier<NoteSyncController> {
  const NoteSyncScope({
    super.key,
    required NoteSyncController controller,
    required super.child,
  }) : super(notifier: controller);
  static NoteSyncController? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<NoteSyncScope>()?.notifier;
}
