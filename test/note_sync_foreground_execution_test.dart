import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/platform/note_sync_controller_stub.dart';
import 'package:lightweight_notes/platform/note_sync_host.dart';

class _PausedController extends UnavailableNoteSyncController {
  bool paused = true;
  int resumes = 0;
  @override
  bool get busy => true; // Refresh may be busy; foreground admission must work.
  @override
  Future<void> foregroundExecutionOpportunity() async {
    paused = false;
    resumes++;
  }
}

void main() {
  testWidgets('foreground resumes admission even with no remaining OS leases', (
    tester,
  ) async {
    final repository = await LibraryRepository.openCatalog(
      store: MemoryKeyValueStore(),
    );
    final controller = _PausedController();
    await tester.pumpWidget(
      NoteSyncHost(
        repository: repository,
        controllerFactory: (_) => controller,
        child: const SizedBox(),
      ),
    );
    tester.binding.handleAppLifecycleStateChanged(
      AppLifecycleState.hidden,
    );
    tester.binding.handleAppLifecycleStateChanged(
      AppLifecycleState.paused,
    );
    tester.binding.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    );
    await tester.pump();
    expect(controller.paused, false);
    expect(controller.resumes, 1);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    await repository.close();
  });
}
