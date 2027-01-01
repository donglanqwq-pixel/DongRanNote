import 'dart:typed_data';

import 'package:flutter/widgets.dart';

import 'note_file_delivery.dart';

export 'note_file_delivery.dart';

class NoteLoginRequest {
  const NoteLoginRequest(this.id, this.center);
  final String id;
  final String center;
  String get qrPayload => 'globalsend:pair:$id';
  Uri get browserUrl =>
      Uri.parse('$center/app/').replace(fragment: 'authorize=$id');
}

String notePlatformName(String platform) => switch (platform.toLowerCase()) {
  'windows' => 'Windows',
  'android' => 'Android',
  'ios' => 'iOS',
  'ipados' => 'iPadOS',
  'macos' || 'mac' => 'macOS',
  'linux' => 'Linux',
  _ => platform,
};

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

  String get platformName => notePlatformName(platform);

  (String, String, String, String) get route =>
      (deviceId, applicationId, installationId, spaceId);
}

/// Independent capabilities from one authenticated directory read. An image
/// invitation is neither a file delivery nor permission to write a notebook.
typedef NoteDeviceCatalog = ({
  List<NoteSyncDevice> notes,
  List<NoteFileRecipient> files,
  List<NoteSyncDevice> imageSenders,
});

/// A live invitation. Only the native adapter knows about the SDK and FFI.
abstract interface class NoteImageRequest {
  bool get pickPage;
  bool get active;
  Future<void> get ended;
  void cancel();
  Future<Uint8List?> accept();
  void setHistory({
    required bool Function() canUndo,
    required bool Function() canRedo,
    required bool Function(bool redo) apply,
  });
  Future<void> finish(Uint8List png);
}

typedef NoteImageHandler = Future<void> Function(
  NoteSyncDevice sender,
  NoteImageRequest request,
);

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

enum NoteExchangeState { off, waiting, exchanging, connected, conflict, failed }

/// Application-facing state; native handles and credentials stay on the SDK
/// executor. UI commands represent user choices, never transport queue entries.
abstract class NoteSyncController extends ChangeNotifier
    implements NoteFileDeliveryController {
  NoteImageHandler? onImageRequest;
  bool get supportsImageRelay => false;
  List<NoteSyncDevice> get imageRelayDevices => const [];
  bool imageRelayEnabled(NoteSyncDevice device) => false;
  String? get imageRelayError => null;
  Future<void> setImageRelay(NoteSyncDevice device, bool enabled) =>
      Future.error(UnsupportedError('当前平台暂不支持图片接力'));

  bool get supportsLibraryExchange => false;
  NoteExchangeState exchangeState(NoteSyncDevice device) =>
      NoteExchangeState.off;
  Future<void> setLibraryExchange(NoteSyncDevice device, bool enabled) =>
      Future.error(UnsupportedError('当前平台暂不支持笔记同步'));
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
    NoteAppAuthorization authorization,
  ) => Future.error(UnsupportedError('当前平台不支持撤销授权'));
  String? get failure;
  List<NoteSyncDevice> get devices;
  String labelFor(NoteSyncDevice device) =>
      (device.name == device.deviceId ? '未命名设备' : device.name);
  String platformFor(NoteSyncDevice device) =>
      labelFor(device).toLowerCase().contains(device.platformName.toLowerCase())
      ? ''
      : device.platformName;
  String describeDevice(NoteSyncDevice device) => [
    labelFor(device),
    if (platformFor(device).isNotEmpty) platformFor(device),
  ].join(' · ');
  Future<void> initialize();
  String? get deviceName => null;
  Future<void> renameDevice(String name) =>
      Future.error(UnsupportedError('当前平台不支持改名'));
  bool get canExitSync => registered;
  Future<void> exitSync() => Future.error(UnsupportedError('当前平台不支持退出账号'));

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
  Future<void> refresh();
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
