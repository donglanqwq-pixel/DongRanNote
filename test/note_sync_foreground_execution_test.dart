import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/platform/note_sync_controller_stub.dart';
import 'package:lightweight_notes/platform/note_sync_host.dart';

class _PausedController extends UnavailableNoteSyncController {
  bool paused = true;
  int resumes = 0;
  final afterSuspensions = <bool>[];
  @override
  bool get busy => true; // Refresh may be busy; foreground admission must work.
  @override
  Future<void> foregroundExecutionOpportunity({
    bool afterSuspension = false,
  }) async {
    paused = false;
    resumes++;
    afterSuspensions.add(afterSuspension);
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
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(controller.paused, false);
    expect(controller.resumes, 1);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    await repository.close();
  });

  for (final platform in [
    TargetPlatform.iOS,
    TargetPlatform.android,
    TargetPlatform.windows,
  ]) {
    testWidgets('$platform only requests Apple rebind after hidden or paused', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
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
      // Cold foreground and short interruptions still use the ordinary refresh.
      final host =
          tester.state(find.byType(NoteSyncHost)) as WidgetsBindingObserver;
      host.didChangeAppLifecycleState(AppLifecycleState.resumed);
      host.didChangeAppLifecycleState(AppLifecycleState.inactive);
      host.didChangeAppLifecycleState(AppLifecycleState.resumed);
      host.didChangeAppLifecycleState(AppLifecycleState.hidden);
      host.didChangeAppLifecycleState(AppLifecycleState.paused);
      host.didChangeAppLifecycleState(AppLifecycleState.inactive);
      host.didChangeAppLifecycleState(AppLifecycleState.resumed);
      host.didChangeAppLifecycleState(AppLifecycleState.resumed);
      // Hidden alone is also a real suspension opportunity (e.g. scene hidden).
      host.didChangeAppLifecycleState(AppLifecycleState.hidden);
      host.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await tester.pump();
      expect(controller.afterSuspensions, [
        false,
        false,
        platform == TargetPlatform.iOS,
        false,
        platform == TargetPlatform.iOS,
      ]);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      await repository.close();
    });
  }
}
