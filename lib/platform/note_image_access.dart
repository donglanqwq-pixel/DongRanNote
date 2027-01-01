import 'dart:typed_data';

import 'package:globalsend_native/globalsend_image_edit.dart';

import '../data/library_repository.dart';
import 'note_sync_controller.dart';

/// Local invitations are scoped to the current account and installation.
/// The directory audience is only a discovery filter, never authorization.
class NoteImageAccess {
  NoteImageAccess(this.repository, String scope) : _key = 'image-edit:$scope';
  final LibraryRepository repository;
  final String _key;
  Map<String, String> _approved = const {};
  Map<String, NoteSyncDevice> _listed = const {};

  bool get configured => _approved.isNotEmpty;
  Set<String> get audience => {
    for (final device in _listed.values)
      if (enabled(device)) device.deviceId,
  };
  Future<void> load() async => _approved = await repository.exchangePeers(_key);

  void update(Iterable<NoteSyncDevice> devices) {
    _listed = {
      for (final device in devices)
        if (device.applicationId == noteGlobalSendApplicationId)
          device.installationId: device,
    };
  }

  bool enabled(NoteSyncDevice device) =>
      device.applicationId == noteGlobalSendApplicationId &&
      _listed[device.installationId]?.deviceId == device.deviceId &&
      _approved[device.installationId] == device.deviceId;

  Future<void> select(NoteSyncDevice device, bool allow) async {
    if (device.applicationId != noteGlobalSendApplicationId ||
        (allow &&
            _listed[device.installationId]?.deviceId != device.deviceId)) {
      throw StateError('请刷新设备后重新选择');
    }
    final next = Map.of(_approved);
    if (allow) {
      next[device.installationId] = device.deviceId;
    } else {
      next.remove(device.installationId);
    }
    await repository.selectExchangePeers(_key, next);
    _approved = next;
  }

  NoteSyncDevice? sender(ImageEditPeer peer) {
    final listed = _listed[peer.installationId];
    if (listed == null ||
        listed.applicationId != peer.applicationId ||
        listed.deviceId != peer.deviceId ||
        !enabled(listed)) {
      return null;
    }
    return listed;
  }
}

/// Keep dart:ffi out of the editor and the web build.
final class NativeNoteImageRequest implements NoteImageRequest {
  NativeNoteImageRequest(this._request);
  final ImageEditRequest _request;
  @override
  bool get pickPage => _request.kind == ImageEditKind.pickPage;
  @override
  bool get active => _request.active;
  @override
  Future<void> get ended => _request.ended;
  @override
  void cancel() => _request.cancel();
  @override
  Future<Uint8List?> accept() => _request.accept();
  @override
  Future<void> finish(Uint8List png) => _request.finish(png);
  @override
  void setHistory({
    required bool Function() canUndo,
    required bool Function() canRedo,
    required bool Function(bool redo) apply,
  }) => _request.setHistory(
    canUndo: canUndo,
    canRedo: canRedo,
    apply: (command) => apply(command == ImageEditCommand.redo),
  );
}
