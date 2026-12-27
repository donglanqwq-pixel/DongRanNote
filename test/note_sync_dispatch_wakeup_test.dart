import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:globalsend_native/globalsend_runtime.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';
import 'package:lightweight_notes/platform/note_sync_android_transport_bridge.dart';
import 'package:lightweight_notes/platform/note_sync_dispatch_wakeup.dart';

NativeDispatchReport report(int delay, {bool attempted = true}) =>
    NativeDispatchReport(
      attempted: attempted,
      transportStatus: 0,
      peerStatus: 0,
      directoryCacheStatus: 0,
      retryAfterMs: delay,
      waitingAuthorization: 0,
      waitingRecovery: 0,
      unplanned: 0,
      moreToScan: false,
    );

// These native dispatcher lifecycle tests use the real event loop, not a
// widget fake clock: the SDK owns monotonic file deadlines and async teardown.
void main() {
  if (!Platform.isWindows) return;
  late NativeBatchStore store;
  late GlobalSendNative core;
  late Directory root;
  setUp(() async {
    root = await (await Directory(
      'build/tool-temp',
    ).absolute.create(recursive: true)).createTemp('dispatch130-');
    core = loadNoteSyncSdk(
      packagedLibraryPath: File(
        'third_party/globalsend_sdk/windows/globalsend_sdk.dll',
      ).absolute.path,
    );
    store = core.openBatchStore(
      NativeBatchOptions(
        databasePath: '${root.path}/provider.sqlite',
        privateAttachmentRoot: (await Directory(
          '${root.path}/files',
        ).create()).path,
        applicationId: 'note-app',
        spaceId: 'library',
        replicaId: 'source',
        maxRecordBytes: 1048576,
        maxAttachmentBytes: 1048576,
      ),
    );
  });
  tearDown(() async {
    store.close();
    expect(root.parent.path, Directory('build/tool-temp').absolute.path);
    await root.delete(recursive: true);
  });

  NoteSyncDispatchWakeup newDriver({
    required Future<NativeDispatchReport> Function() pump,
    required NativeBatchStore store,
    required Future<NativeDispatchReport> Function(String) pumpFile,
    required void Function(NativeDispatchReport) onReport,
    required void Function(Object, StackTrace) onError,
    bool allowAutomaticSync = true,
    Future<Map<String, dynamic>> Function(RuntimePublication)? publish,
  }) => NoteSyncDispatchWakeup(
    core: core,
    instanceId: 'instance',
    groupId: 'group',
    allowAutomaticSync: allowAutomaticSync,
    publish: publish ?? (_) async => <String, dynamic>{},
    store: store,
    pump: pump,
    pumpFile: pumpFile,
    onReport: onReport,
    onError: onError,
  );

  Future<NativeDispatchReport> noFile(String id) => fail('unexpected file $id');
  void admit(String id) {
    final source = File('${root.path}/$id.bin')..writeAsBytesSync([1, 2, 3]);
    store.submitFiles(
      requestId: id,
      files: [
        NativeFileSource(
          fileId: 'export',
          displayName: 'test.png',
          absolutePath: source.path,
          byteLength: 3,
        ),
      ],
      plan: NativeDispatchPlan(
        instanceId: 'instance',
        groupId: 'group',
        service: 'fileTransfer',
        targets: [
          NativeDispatchTarget(
            deviceId: 'target',
            applicationId: 'dev.globalsend.globalsend',
            installationId: 'destination',
            spaceId: nativeFileInboxSpace,
          ),
        ],
      ),
      expectedSequence: store.fileSequence,
    );
  }

  test('waiting discovery leaves screenshot dispatch available', () async {
    final exchange = Completer<NativeDispatchReport>();
    final calls = <String>[];
    admit('screenshot');
    final driver = newDriver(
      store: store,
      pump: () {
        calls.add('notebook');
        return exchange.future;
      },
      pumpFile: (id) async {
        calls.add(id);
        // Waiting for the receipt owns no handles. A terminal file report
        // would also wake the general loop to reconcile the original task.
        return report(60000);
      },
      onReport: (_) {},
      onError: (error, _) => fail('$error'),
    );
    try {
      await driver.session.recovered;
      await Future<void>.delayed(Duration.zero);
      final discovery = driver.session.runDeferredMaintenance(() async {
        calls.add('discovery');
      });
      await Future<void>.delayed(Duration.zero);
      driver.fileReady('screenshot');
      await Future<void>.delayed(Duration.zero);
      expect(calls, ['notebook', 'screenshot']);
      exchange.complete(report(-1));
      expect(await discovery.timeout(const Duration(seconds: 2)), isTrue);
      expect(calls, ['notebook', 'screenshot', 'discovery']);
    } finally {
      if (!exchange.isCompleted) exchange.complete(report(-1));
      await driver.close();
    }
  });

  test('file advances during sync and both drain before shutdown', () async {
    final sync = Completer<NativeDispatchReport>();
    final file = Completer<NativeDispatchReport>();
    final calls = <String>[];
    admit('a');
    admit('b');
    final driver = newDriver(
      store: store,
      pump: () {
        calls.add('sync');
        return sync.future;
      },
      pumpFile: (id) {
        calls.add(id);
        return file.future;
      },
      onReport: (_) => fail('report after shutdown'),
      onError: (error, _) => fail('$error'),
    );
    await driver.session.recovered;
    await Future<void>.delayed(Duration.zero);
    driver
      ..fileReady('a')
      ..fileReady('a')
      ..fileReady('b');
    await Future<void>.delayed(Duration.zero);
    expect(calls, ['sync', 'a']);
    var closed = false;
    final closing = driver.close().then((_) => closed = true);
    sync.complete(report(-1));
    await Future<void>.delayed(Duration.zero);
    expect(closed, isFalse);
    file.complete(report(0));
    await closing;
    expect(calls, ['sync', 'a']);
  });

  test('one busy file yields to another, management holds both lanes and closing releases sleepers', () async {
    for (final name in ['a', 'b']) {
      admit(name);
    }
    final calls = <String>[];
    final secondStarted = Completer<void>();
    final retried = Completer<void>();
    var firstFile = true;
    final driver = newDriver(
      store: store,
      pump: () async {
        calls.add('sync');
        return report(-1);
      },
      pumpFile: (id) async {
        calls.add(id);
        if (firstFile) {
          firstFile = false;
          throw GlobalSendNativeException(NativeCallStatus.busy.index);
        }
        if (id == 'b') {
          secondStarted.complete();
        } else {
          retried.complete();
        }
        return report(30000);
      },
      onReport: (_) {},
      onError: (error, _) => fail('$error'),
    );
    addTearDown(driver.close);
    await driver.session.recovered;
    await Future<void>.delayed(Duration.zero);
    expect(calls, ['sync']);
    driver
      ..fileReady('a')
      ..fileReady('b');
    await secondStarted.future.timeout(const Duration(seconds: 3));
    expect(calls, ['sync', 'a', 'b']);
    await driver.session.withDispatcherIdle(() async {
      driver.session.wake();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(calls, ['sync', 'a', 'b']);
    });
    await retried.future.timeout(const Duration(seconds: 3));
    await driver.session.pause();
    final heldCalls = calls.length;
    driver.signal(NativeDispatchSignal.networkChanged);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(calls.length, heldCalls);
    await driver.close();
    expect(calls.length, heldCalls);
  });

  test('queued management turns share one dispatch pause', () async {
    var calls = 0;
    final driver = newDriver(
      pump: () async {
        calls++;
        return report(-1);
      },
      store: store,
      pumpFile: noFile,
      onReport: (_) {},
      onError: (error, _) => fail('$error'),
    );
    await driver.session.recovered;
    await Future<void>.delayed(Duration.zero);
    final entered = Completer<void>();
    final release = Completer<void>();
    final first = driver.session.withDispatcherIdle(() async {
      driver.signal(NativeDispatchSignal.networkChanged);
      entered.complete();
      await release.future;
    });
    final second = driver.session.withDispatcherIdle(() async {
      // Already queued management must precede another native exchange.
      expect(calls, 1);
    });
    await entered.future;
    release.complete();
    await Future.wait([first, second]);
    await Future<void>.delayed(Duration.zero);
    expect(calls, 2);
    await driver.session.withDispatcherIdle(() async {
      expect(calls, 2);
    });
    await driver.close();
    await Future<void>.delayed(Duration.zero);
    expect(calls, 2);
  });

  test('a rejected pump does not strand the next queued target', () async {
    var calls = 0;
    final reports = <NativeDispatchReport>[];
    final errors = <Object>[];
    final driver = newDriver(
      pump: () async {
        switch (++calls) {
          case 1:
            throw GlobalSendNativeException(NativeCallStatus.busy.index);
          case 2:
            throw GlobalSendNativeException(
              NativeCallStatus.networkError.index,
            );
          default:
            return report(-1);
        }
      },
      store: store,
      pumpFile: noFile,
      onReport: reports.add,
      onError: (error, _) => errors.add(error),
    );
    await driver.session.recovered;
    await Future<void>.delayed(Duration.zero);
    expect(errors, isEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 250));
    expect(calls, 2);
    expect(
      (errors.single as GlobalSendNativeException).callStatus,
      NativeCallStatus.networkError,
    );
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(reports.single.retryAfterMs, -1);
    await Future<void>.delayed(const Duration(seconds: 5));
    expect(calls, 3);
    await driver.close();
  });

  test('pause cancels a busy wakeup and auth failures stay stopped', () async {
    var calls = 0;
    final errors = <Object>[];
    final driver = newDriver(
      pump: () async {
        final status = ++calls == 1
            ? NativeCallStatus.busy
            : NativeCallStatus.authenticationFailed;
        throw GlobalSendNativeException(status.index);
      },
      store: store,
      pumpFile: noFile,
      onReport: (_) => fail('no dispatch report returned'),
      onError: (error, _) => errors.add(error),
    );
    await driver.session.recovered;
    await Future<void>.delayed(Duration.zero);
    await driver.session.pause();
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(calls, 1);
    await driver.session.resume(allowAutomaticSync: true);
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(const Duration(seconds: 5));
    expect(calls, 2);
    expect(
      (errors.single as GlobalSendNativeException).callStatus,
      NativeCallStatus.authenticationFailed,
    );
    await driver.close();
  });

  test(
    'center management drains native work and retains wake signals',
    () async {
      final first = Completer<NativeDispatchReport>();
      final resumed = Completer<void>();
      final entered = Completer<void>();
      final release = Completer<void>();
      var calls = 0;
      final driver = newDriver(
        pump: () async {
          if (++calls == 1) return first.future;
          resumed.complete();
          return report(-1);
        },
        store: store,
        pumpFile: noFile,
        onReport: (_) {},
        onError: (e, _) => fail('$e'),
      );
      await driver.session.recovered;
      await Future<void>.delayed(Duration.zero);
      final management = driver.session.withDispatcherIdle(() async {
        entered.complete();
        await release.future;
      });
      driver.signal(NativeDispatchSignal.authorizationChanged);
      await Future<void>.delayed(Duration.zero);
      expect(entered.isCompleted, false);
      first.complete(report(0));
      await entered.future;
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(calls, 1);
      release.complete();
      await management;
      await resumed.future;
      await driver.close();
      expect(calls, 2);
    },
  );

  test('host uses only SDK wake reports and preserves events arriving during a pump', () async {
    final first = Completer<NativeDispatchReport>();
    final next = Completer<void>();
    var calls = 0;
    final driver = newDriver(
      pump: () async {
        if (++calls == 1) return first.future;
        return report(-1);
      },
      store: store,
      pumpFile: noFile,
      onReport: (_) {
        if (calls == 2) next.complete();
      },
      onError: (e, _) => fail('$e'),
    );
    await driver.session.recovered;
    await Future<void>.delayed(Duration.zero);
    driver.signal(NativeDispatchSignal.reconciled);
    driver.signal(NativeDispatchSignal.networkChanged);
    expect(calls, 1);
    first.complete(report(-1));
    await next.future.timeout(const Duration(seconds: 5));
    await driver.close();
    expect(calls, 2);
  });

  test('zero and positive SDK delays advance once each and close waits for active native work', () async {
    final third = Completer<NativeDispatchReport>();
    final started = Completer<void>();
    var calls = 0;
    final driver = newDriver(
      pump: () async {
        calls++;
        if (calls == 1) return report(0);
        if (calls == 2) return report(10);
        started.complete();
        return third.future;
      },
      store: store,
      pumpFile: noFile,
      onReport: (_) {},
      onError: (e, _) => fail('$e'),
    );
    await driver.session.recovered;
    await started.future.timeout(const Duration(seconds: 5));
    var closed = false;
    final closing = driver.close().then((_) => closed = true);
    await Future<void>.delayed(Duration.zero);
    expect(closed, false);
    third.complete(report(0));
    await closing;
    expect(calls, 3);
    expect(
      () => driver.signal(NativeDispatchSignal.networkChanged),
      throwsStateError,
    );
  });

  test(
    'startup retains original pending IDs and paused changes recover once',
    () async {
      void submit(String id) {
        if (store.reconcile(id)) return;
        store.submitDispatched(
          batchId: id,
          payload: utf8.encode('{"revision":"$id"}'),
          targets: ['target'],
          plan: NativeDispatchPlan(
            instanceId: 'instance',
            groupId: 'group',
            targets: [
              NativeDispatchTarget(
                deviceId: 'target',
                applicationId: 'note-app',
                installationId: 'destination',
                spaceId: 'library',
              ),
            ],
          ),
          expectedSequence: store.metadataSequence,
        );
      }

      submit('old-request');
      final sequence = store.metadataSequence;
      store.close();
      store = core.openBatchStore(
        NativeBatchOptions(
          databasePath: '${root.path}/provider.sqlite',
          privateAttachmentRoot: '${root.path}/files',
          applicationId: 'note-app',
          spaceId: 'library',
          replicaId: 'source',
          maxRecordBytes: 1048576,
          maxAttachmentBytes: 1048576,
        ),
      );
      final publications = <RuntimePublication>[];
      var calls = 0;
      final driver = newDriver(
        store: store,
        allowAutomaticSync: false,
        publish: (reason) async {
          publications.add(reason);
          final id = reason == RuntimePublication.startup
              ? 'old-request'
              : 'resumed-change';
          submit(id);
          return {'batchId': id};
        },
        pump: () async {
          calls++;
          return report(-1);
        },
        pumpFile: noFile,
        onReport: (_) {},
        onError: (e, _) => fail('$e'),
      );
      addTearDown(driver.close);
      expect(await driver.session.recovered, {'batchId': 'old-request'});
      expect(store.metadataSequence, sequence);
      await driver.session.pause();
      final pausedCalls = calls;
      driver.session
        ..notifyChanged()
        ..notifyChanged();
      await driver.session.networkChanged(allowAutomaticSync: true);
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(calls, pausedCalls);
      expect(publications, [RuntimePublication.startup]);
      final changed = driver.session.publications.firstWhere(
        (row) => row.reason == RuntimePublication.changes,
      );
      await driver.session.resume(allowAutomaticSync: false);
      expect((await changed.timeout(const Duration(seconds: 3))).result, {
        'batchId': 'resumed-change',
      });
      expect(publications, [
        RuntimePublication.startup,
        RuntimePublication.changes,
      ]);
      expect(
        await driver.session
            .pendingTargets()
            .map((row) => row.batchId)
            .toList(),
        ['old-request', 'resumed-change'],
      );
      expect(store.metadataSequence, greaterThan(sequence));
    },
  );

  test('manual publication bounds mobile intake and deferred results survive suspension and reopen', () async {
    void submit(String id) {
      if (store.reconcile(id)) return;
      store.submitDispatched(
        batchId: id,
        payload: utf8.encode('{"revision":"$id"}'),
        targets: ['target'],
        plan: NativeDispatchPlan(
          instanceId: 'instance',
          groupId: 'group',
          targets: [
            const NativeDispatchTarget(
              deviceId: 'target',
              applicationId: 'note-app',
              installationId: 'destination',
              spaceId: 'library',
            ),
          ],
        ),
        expectedSequence: store.metadataSequence,
      );
    }

    void reopen() {
      store.close();
      store = core.openBatchStore(
        NativeBatchOptions(
          databasePath: '${root.path}/provider.sqlite',
          privateAttachmentRoot: '${root.path}/files',
          applicationId: 'note-app',
          spaceId: 'library',
          replicaId: 'source',
          maxRecordBytes: 1048576,
          maxAttachmentBytes: 1048576,
        ),
      );
    }

    submit('A');
    reopen();
    final policy = NoteMobileSyncPolicy()..updateNetwork(71);
    final deferred = <RuntimePublicationDeferred<Map<String, dynamic>>>[];
    var nextId = 'B';
    Completer<void>? entered, release;
    Map<String, dynamic>? lastPublication;
    final driver = newDriver(
      store: store,
      allowAutomaticSync: false,
      publish: (reason) async {
        if (reason == RuntimePublication.manual) {
          submit(nextId);
          final result = <String, dynamic>{'batchId': nextId};
          lastPublication = result;
          entered?.complete();
          await release?.future;
          return result;
        }
        return {'batchId': 'A'};
      },
      pump: () async => report(-1),
      pumpFile: noFile,
      onReport: (_) {},
      onError: (e, _) => fail('$e'),
    );
    addTearDown(driver.close);
    await driver.session.recovered;
    // Compose the same success-only admission rule as the host, without an
    // Android channel, a center or any claim about operating-system execution.
    Future<Map<String, dynamic>> manual() async {
      try {
        final result = await driver.session.syncNow();
        final pending = await driver.session
            .pendingTargets()
            .map((row) => row.batchId)
            .toList();
        policy.beginManual(pending);
        return result;
      } on RuntimePublicationDeferred<Map<String, dynamic>> catch (result) {
        deferred.add(result);
        return result.result;
      }
    }

    bool attachment(String id) =>
        policy.allowAttachment({'spaceId': 'library', 'batchId': id});
    void expectSealed() {
      expect(policy.window, NoteReceiveWindow.receipts);
      expect(policy.allowDirect, isFalse);
      expect(policy.allowRelayPoll, isFalse);
      for (final id in ['A', 'B', 'C', 'D', 'E']) {
        expect(attachment(id), isFalse, reason: id);
      }
      expect(policy.allowAttachment({'spaceId': nativeFileInboxSpace}), isTrue);
    }

    expectSealed();
    entered = Completer<void>();
    release = Completer<void>();
    final successful = manual();
    await entered.future.timeout(const Duration(seconds: 3));
    expectSealed(); // Local B admission alone cannot open intake.
    release.complete();
    expect(await successful, {'batchId': 'B'});
    expect(policy.window, NoteReceiveWindow.current);
    expect(policy.allowDirect, isTrue);
    expect(policy.allowRelayPoll, isTrue);
    expect(attachment('A'), isTrue);
    expect(attachment('B'), isTrue);
    final originalRound = policy.round;
    await driver.session.withDispatcherIdle(() async {
      submit('C');
      driver.signal(NativeDispatchSignal.authorizationChanged);
      driver.signal(NativeDispatchSignal.reconciled);
      driver.signal(NativeDispatchSignal.networkChanged);
      expect(
        policy.updateNetwork(71),
        isFalse,
      ); // Listener rebind, same network.
    });
    await Future<void>.delayed(Duration.zero);
    expect(policy.round, originalRound);
    expect(policy.window, NoteReceiveWindow.current);
    expect(attachment('A'), isTrue);
    expect(attachment('B'), isTrue);
    expect(attachment('C'), isFalse);
    policy.gotPage(originalRound, hasMore: false, transferStatus: 0);
    expect(policy.window, NoteReceiveWindow.finish);
    policy.finishPage(originalRound, hasMore: false, needsProof: false);
    expect(policy.window, NoteReceiveWindow.receipts);

    for (final pause in [true, false]) {
      nextId = pause ? 'D' : 'E';
      policy.updateNetwork(pause ? 72 : 73, reset: true);
      expectSealed();
      entered = Completer<void>();
      release = Completer<void>();
      final interrupted = manual();
      await entered.future.timeout(const Duration(seconds: 3));
      final transition = pause
          ? driver.session.pause()
          : driver.session.networkChanged(allowAutomaticSync: false);
      release.complete();
      final result = await interrupted;
      await transition;
      expect(result, {'batchId': nextId});
      expect(identical(result, lastPublication), isTrue);
      expect(identical(deferred.last.result, result), isTrue);
      expectSealed();
      if (pause) {
        await driver.session.resume(allowAutomaticSync: false);
      }
      await driver.session.withDispatcherIdle(() async {
        driver.signal(NativeDispatchSignal.networkChanged);
      });
      await Future<void>.delayed(Duration.zero);
      expectSealed(); // Resuming or rebinding never repeats beginManual.
    }
    expect(deferred, hasLength(2));
    final ids = await driver.session
        .pendingTargets()
        .map((row) => row.batchId)
        .toList();
    expect(ids, ['A', 'B', 'C', 'D', 'E']);
    final sequence = store.metadataSequence;
    await driver.close();
    reopen();
    expect(store.metadataSequence, sequence);
    expect(
      store.outboundRange(pendingOnly: false).map((row) => row.batchId),
      ids,
    );
    for (final id in ids) {
      expect(store.reconcile(id), isTrue);
      expect(
        store.dispatchPlan(id)!.targets.single.installationId,
        'destination',
      );
    }
  });
}
