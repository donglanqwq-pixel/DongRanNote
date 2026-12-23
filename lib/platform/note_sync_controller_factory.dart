import '../data/library_repository.dart';
import 'note_sync_controller.dart';
import 'note_sync_controller_stub.dart'
    if (dart.library.io) 'note_sync_controller_io.dart'
    as platform;

NoteSyncController createNoteSyncController(LibraryRepository repository) =>
    platform.createPlatformNoteSyncController(repository);
