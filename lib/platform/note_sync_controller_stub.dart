import '../data/library_repository.dart';
import 'note_sync_controller.dart';

NoteSyncController createPlatformNoteSyncController(
  LibraryRepository repository,
) => UnavailableNoteSyncController();

class UnavailableNoteSyncController extends NoteSyncController {
  @override
  bool get supported => false;
  @override
  bool get loading => false;
  @override
  bool get busy => false;
  @override
  bool get registered => false;
  @override
  String? get origin => null;
  @override
  String? get deviceId => null;
  @override
  String? get failure => null;
  @override
  List<NoteSyncDevice> get devices => const [];
  @override
  Future<void> initialize() async {}
  @override
  Future<void> close() async {}
  @override
  Future<void> refresh() async => throw UnsupportedError('当前平台尚未接通文件发送服务');
}
