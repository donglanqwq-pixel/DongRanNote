import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/platform/storage_io.dart';
import 'package:lightweight_notes/platform/note_sync_controller_io.dart';

import '../test/support/note_sync_mixed_endpoint.dart';

/// Test-only aggregate observation. No per-event logging, storage or coordinates.
class _DeviceInputObservation {
  _DeviceInputObservation(this.binding);
  final IntegrationTestWidgetsFlutterBinding binding;
  final Stopwatch clock = Stopwatch();
  Timer? timer;
  bool active = false, timedOut = false;
  int down = 0, move = 0, up = 0, cancel = 0;
  int firstPointerUs = -1, lastPointerUs = -1, maxPointerGapUs = 0;
  int lastTickUs = 0, maxEventLoopGapUs = 0, ticks = 0;
  static const timerPeriodUs = 100000;

  void begin() {
    end();
    down = move = up = cancel = 0;
    firstPointerUs = lastPointerUs = -1;
    maxPointerGapUs = lastTickUs = maxEventLoopGapUs = ticks = 0;
    timedOut = false;
    clock.reset();
    clock.start();
    active = true;
    binding.pointerRouter.addGlobalRoute(observe);
    // A real host-event-loop timer, independent of WidgetTester frame pumping.
    timer = Zone.root.run(
      () => Timer.periodic(
        const Duration(microseconds: timerPeriodUs),
        (_) => tick(),
      ),
    );
  }

  void observe(PointerEvent event) {
    if (!active ||
        binding.pointerEventSource != TestBindingEventSource.device) {
      return;
    }
    if (event is PointerDownEvent) {
      down++;
    } else if (event is PointerMoveEvent) {
      move++;
    } else if (event is PointerUpEvent) {
      up++;
    } else if (event is PointerCancelEvent) {
      cancel++;
    } else {
      return;
    }
    final now = clock.elapsedMicroseconds;
    if (lastPointerUs >= 0 && now - lastPointerUs > maxPointerGapUs) {
      maxPointerGapUs = now - lastPointerUs;
    }
    if (firstPointerUs < 0) {
      firstPointerUs = now;
    }
    lastPointerUs = now;
  }

  void tick() {
    if (!active) {
      return;
    }
    final now = clock.elapsedMicroseconds;
    if (now - lastTickUs > maxEventLoopGapUs) {
      maxEventLoopGapUs = now - lastTickUs;
    }
    lastTickUs = now;
    ticks++;
  }

  void end({bool timeout = false}) {
    if (!active) {
      return;
    }
    // Include a blocked final interval even when stop beats the next timer tick.
    final tail = clock.elapsedMicroseconds - lastTickUs;
    if (tail > maxEventLoopGapUs) {
      maxEventLoopGapUs = tail;
    }
    active = false;
    timedOut = timeout;
    timer?.cancel();
    timer = null;
    binding.pointerRouter.removeGlobalRoute(observe);
    clock.stop();
  }

  Map<String, Object?> snapshot() => {
    'source': 'framework-routed-os-pointer-events',
    'active': active,
    'timedOut': timedOut,
    'down': down,
    'move': move,
    'up': up,
    'cancel': cancel,
    'leaseDurationUs': clock.elapsedMicroseconds,
    'pointerSpanUs': firstPointerUs < 0 ? 0 : lastPointerUs - firstPointerUs,
    'maxPointerArrivalGapUs': maxPointerGapUs,
    'timerPeriodUs': timerPeriodUs,
    'timerTicks': ticks,
    'maxEventLoopTimerGapUs': maxEventLoopGapUs,
  };
}

/// Observe receipt while HOME is showing without pumping a frame or waking sync.
class _BackgroundObservation with WidgetsBindingObserver {
  _BackgroundObservation(this.repository, this.path) {
    WidgetsBinding.instance.addObserver(this);
    repository.addListener(record);
    record();
  }
  final LibraryRepository repository;
  final String path;
  String lifecycle = 'resumed';
  Future<void> pending = Future<void>.value();
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    lifecycle = state.name;
    record();
  }

  void record() {
    final snapshot = {
      'observedAt': DateTime.now().toUtc().toIso8601String(),
      'lifecycle': lifecycle,
      'notes': [
        for (final note in repository.catalogEntries)
          {'id': note.id, 'title': note.title},
      ],
    };
    pending = pending.then((_) => mixedJsonFile(path, snapshot));
  }

  Future<void> close() async {
    repository.removeListener(record);
    WidgetsBinding.instance.removeObserver(this);
    await pending;
  }
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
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
    final originalPointerPropagation =
        binding.shouldPropagateDevicePointerEvents;
    Timer? inputLease;
    final inputObservation = _DeviceInputObservation(binding);
    Map<String, Object?> deviceInput(bool enabled) {
      inputLease?.cancel();
      binding.shouldPropagateDevicePointerEvents = enabled;
      if (enabled) {
        inputObservation.begin();
        inputLease = Timer(const Duration(seconds: 30), () {
          inputObservation.end(timeout: true);
          binding.shouldPropagateDevicePointerEvents =
              originalPointerPropagation;
        });
      } else {
        inputObservation.end();
      }
      return inputObservation.snapshot();
    }

    _BackgroundObservation? observation;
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
        loginTestOrigin: config['loginTestOrigin'] as String,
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
        setDevicePointerEvents: deviceInput,
        tester: tester,
        repository: repository,
        controller: controller,
        config: config,
        runtimeStatus: () => status,
        runtimeEnvironment: () async =>
            (await harness.invokeMapMethod<String, dynamic>('environment'))!,
      );
      observation = _BackgroundObservation(
        repository,
        '${control.path}/background-observation.json',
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
      inputLease?.cancel();
      inputObservation.end();
      binding.shouldPropagateDevicePointerEvents = originalPointerPropagation;
      await tester.runAsync(() async {
        await observation?.close();
      });
      if (!endpoint.closed) {
        await tester.runAsync(() async {
          await endpoint.controller.close();
          await endpoint.repository.close();
        });
      }
    }
  }, timeout: const Timeout(Duration(hours: 3)));
}
