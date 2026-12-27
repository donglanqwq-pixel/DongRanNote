import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/platform/note_sync_controller_io.dart';
import 'package:lightweight_notes/platform/storage_io.dart';

import 'support/note_sync_mixed_endpoint.dart';

void main() {
  final path = Platform.environment['NOTE_SYNC_MIXED_CONFIG'];
  if (path != null) {
    LiveTestWidgetsFlutterBinding().framePolicy =
        LiveTestWidgetsFlutterBindingFramePolicy.onlyPumps;
  }
  testWidgets(
    'isolated Windows endpoint for Android mixed acceptance',
    (tester) async {
      final config = (await tester.runAsync(
        () async =>
            jsonDecode(await File(path!).readAsString())
                as Map<String, dynamic>,
      ))!;
      final allowed = (await tester.runAsync(
        () =>
            Directory('build/verification/note-sync-android-mixed')
                .resolveSymbolicLinks(),
      ))!.replaceAll('\\', '/').toLowerCase();
      for (final key in ['dataRoot', 'controlRoot']) {
        final actual = (await tester.runAsync(
          () => Directory(config[key] as String).resolveSymbolicLinks(),
        ))!.replaceAll('\\', '/').toLowerCase();
        if (!actual.startsWith('$allowed/')) {
          throw StateError('Outside fixture root');
        }
      }
      tester.view.physicalSize = const Size(1120, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final repo = (await tester.runAsync(
        () async => LibraryRepository.openCatalog(
          store: await PageBlockStore.open(
            await FileKeyValueStore.open(
              Directory(config['dataRoot'] as String),
            ),
          ),
        ),
      ))!;
      Map<String, dynamic> status = {};
      final controller = WindowsNoteSyncController.forIsolatedTest(
        repo,
        dllPath: config['sdk'] as String,
        centerCaPem: Uint8List.fromList(utf8.encode(config['caPem'] as String)),
        loginTestOrigin: config['loginTestOrigin'] as String,
        bindIp: config['bindIp'] as String,
        publishedIp: config['testPublishedIp'] as String,
        controlPort: config['controlPort'] as int,
        attachmentPort: config['attachmentPort'] as int,
        onRuntimeStatus: (value) => status = value,
      );
      MixedNoteEndpoint? endpoint;
      addTearDown(() async {
        await tester.runAsync(() async {
          if (endpoint?.closed != true) {
            await controller.close();
            await repo.close();
          }
        });
        controller.dispose();
      });
      await tester.runAsync(controller.initialize);
      endpoint = MixedNoteEndpoint(
        tester: tester,
        repository: repo,
        controller: controller,
        config: config,
        runtimeStatus: () => status,
      );
      await endpoint.mountAndRegister();
      await endpoint.serve();
    },
    skip: !Platform.isWindows || path == null,
    timeout: const Timeout(Duration(minutes: 40)),
  );
}
