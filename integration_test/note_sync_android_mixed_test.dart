import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/platform/storage_io.dart';
import 'package:lightweight_notes/platform/note_sync_controller_io.dart';

import '../test/support/note_sync_mixed_endpoint.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const encoded = String.fromEnvironment('NOTE_MIXED_ANDROID_CONFIG');
  testWidgets('Android system TLS and original Note business executor', (
    tester,
  ) async {
    expect(Platform.isAndroid, isTrue);
    expect(encoded, isNotEmpty);
    final config = Map<String, dynamic>.from(
      jsonDecode(utf8.decode(base64Decode(encoded))) as Map,
    );
    config['useProductionHost'] = true;
    const harness = MethodChannel('lightweight_notes/sdk_acceptance');
    final environment = await tester.runAsync(() async {
      final until = DateTime.now().add(const Duration(seconds: 20));
      while (true) {
        try {
          return (await harness.invokeMapMethod<String, dynamic>(
            'environment',
          ))!;
        } on MissingPluginException {
          if (DateTime.now().isAfter(until)) rethrow;
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      }
    });
    late MixedNoteEndpoint endpoint;
    await tester.runAsync(() async {
      final support = await getApplicationSupportDirectory();
      final external = (await getExternalStorageDirectory())!;
      final base = await Directory(
        '${support.path}/sdk-acceptance/${config['runId']}',
      ).create(recursive: true);
      final count = File('${base.path}/boot-count.txt');
      final boot = await count.exists()
          ? int.parse(await count.readAsString()) + 1
          : 1;
      await count.writeAsString('$boot', flush: true);
      final controlBase = await Directory(
        '${external.path}/note-sdk-acceptance/${config['runId']}',
      ).create(recursive: true);
      final control = await Directory('${controlBase.path}/boot-$boot')
          .create();
      config['controlRoot'] = control.path;
      config['dataRoot'] = '${base.path}/data';
      final repository = await LibraryRepository.openCatalog(
        store: await PageBlockStore.open(
          await FileKeyValueStore.open(Directory(config['dataRoot'] as String)),
        ),
      );
      Map<String, dynamic> status = {};
      Object? lastDiagnostic;
      var diagnosticId = 0;
      final controller = WindowsNoteSyncController.forIsolatedTest(
        repository,
        dllPath: 'libglobalsend_sdk.so',
        centerCaPem: Uint8List(0),
        loginTestOrigin: config['origin'] as String,
        bindIp: config['bindIp'] as String,
        publishedIp: config['testPublishedIp'] as String,
        controlPort: config['controlPort'] as int,
        attachmentPort: config['attachmentPort'] as int,
        onRuntimeStatus: (value) {
          status = value;
          final diagnostic = value['testNativeFailure'];
          if (diagnostic != null && !identical(lastDiagnostic, diagnostic)) {
            lastDiagnostic = diagnostic;
            unawaited(
              mixedJsonFile(
                '${control.path}/native-failure-${++diagnosticId}.json',
                diagnostic,
              ),
            );
          }
          if (value['testClosePhase'] == 'resourcesClosed') {
            unawaited(
              mixedJsonFile('${control.path}/runtime-resources-closed.json', {
                'phase': 'resourcesClosed',
              }),
            );
          }
        },
      );
      endpoint = MixedNoteEndpoint(
        tester: tester,
        repository: repository,
        controller: controller,
        config: config,
        runtimeStatus: () => status,
        runtimeEnvironment: () async =>
            (await harness.invokeMapMethod<String, dynamic>('environment'))!,
      );
      await File('${controlBase.path}/active-control.json').writeAsString(
        jsonEncode({
          'controlRoot': control.path,
          'boot': boot,
          'environment': environment,
          'privateBase': base.path,
          'appPackage': 'com.donglan.dongrannote.sdkacceptance',
        }),
        flush: true,
      );
    });
    try {
      await tester.runAsync(endpoint.controller.initialize);
      await endpoint.mountAndRegister();
      await endpoint.serve();
    } catch (error, stack) {
      await tester.runAsync(
        () => mixedJsonFile('${endpoint.config['controlRoot']}/failure.json', {
          'error': '$error',
          'stack': '$stack',
          'status': endpoint.status(),
        }),
      );
      rethrow;
    } finally {
      if (!endpoint.closed) {
        await tester.runAsync(() async {
          await endpoint.controller.close();
          await endpoint.repository.close();
        });
      }
    }
  }, timeout: const Timeout(Duration(hours: 3)));
}
