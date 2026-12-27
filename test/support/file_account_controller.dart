import 'package:lightweight_notes/platform/note_sync_controller.dart';

class FakeFileAccountController extends NoteSyncController {
  @override
  bool supported = true;
  @override
  bool loading = false;
  @override
  bool busy = false;
  @override
  bool registered = false;
  @override
  bool supportsLocalAssociation = true;
  @override
  String? origin = 'https://example.test';
  @override
  String? deviceId = 'device-local';
  @override
  String? installationId = 'install-local';
  @override
  String? deviceName = '书房电脑';
  @override
  String? failure;
  @override
  List<NoteSyncDevice> devices = [];
  @override
  Future<void> initialize() async {}
  int configurations = 0;
  @override
  Future<void> configure({
    required String origin,
    required String prefix,
    required NoteSyncEnrollment mode,
    required String name,
    required String secret,
  }) async {
    configurations++;
  }
  @override
  Future<void> refresh() async {
    notifyListeners();
  }

  @override
  Future<void> close() async {}
  @override
  Future<void> renameDevice(String name) async {
    deviceName = name;
    notifyListeners();
  }

  @override
  Future<void> exitSync() async {
    registered = false;
    notifyListeners();
  }
}
