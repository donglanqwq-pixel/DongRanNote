import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/platform/storage_io.dart';
import 'package:lightweight_notes/experiments/stroke_save_session.dart';

class _Gate implements KeyValueStore {
  _Gate(this.inner);
  final FileKeyValueStore inner;
  Completer<void>? entered, release;
  void blockNext() {
    entered = Completer<void>();
    release = Completer<void>();
  }

  @override
  Future<Uint8List?> read(String k) => inner.read(k);
  @override
  Future<List<String>> keys() => inner.keys();
  @override
  Future<void> commit(
    Map<String, Uint8List> w, {
    Set<String> deletes = const {},
  }) async {
    final wait = release;
    if (wait != null) {
      release = null;
      entered!.complete();
      await wait.future;
    }
    await inner.commit(w, deletes: deletes);
  }

  @override
  Future<void> close() => inner.close();
}

void main() {
  late Directory dir;
  late _Gate gate;
  late LibraryRepository repo;
  late Notebook note;
  setUp(() async {
    dir = await (await Directory('build').create(recursive: true))
        .createTemp('stroke-session-');
    gate = _Gate(await FileKeyValueStore.open(dir));
    repo = await LibraryRepository.open(store: gate);
    note = await repo.createNotebook('synthetic');
  });
  tearDown(() async {
    await repo.close();
    await dir.delete(recursive: true);
  });
  StrokeSaveSession session() =>
      StrokeSaveSession.open(repo, note.id, enableExperimentalSession: true);
  NoteObject stroke(int n) => NoteObject(
    id: 'ink$n',
    type: ObjectType.ink,
    points: [InkPoint(n.toDouble(), 2)],
  );
  void add(StrokeSaveSession s, int n) {
    final t = s.beginInkStroke(note.pages.first.id);
    expect(t, isNotNull);
    s.finishInkStroke(t!, stroke(n));
  }

  test('invalid geometry is rejected without consuming reservation or publishing unreadable data', () async {
    final s = session(), token = s.beginInkStroke(note.pages.first.id)!;
    final invalid = [
      stroke(1).copyWith(width: -1),
      stroke(1).copyWith(points: [const InkPoint(1e10, 2)]),
      stroke(1).copyWith(points: [const InkPoint(double.nan, 2)]),
      stroke(1).copyWith(points: [const InkPoint(1, 2, time: double.infinity)]),
    ];
    for (final object in invalid) {
      expect(() => s.finishInkStroke(token, object), throwsFormatException);
      expect(s.activeStrokes, 1);
      expect(s.unacknowledgedStrokes, 1);
      expect(s.workingNotebook.pages.first.objects, isEmpty);
      expect(repo.notebook(note.id)!.pages.first.objects, isEmpty);
    }
    s.finishInkStroke(token, stroke(1));
    expect(await s.flush(), true);
    expect(s.unacknowledgedStrokes, 0);
    expect(await s.close(), true);
    final reopened = await LibraryRepository.open(
      store: await FileKeyValueStore.open(dir),
    );
    expect((await reopened.checkIntegrity()).errors, isEmpty);
    await reopened.close();
  });

  test('explicit recovery transfer retains unsaved strokes and releases ownership without saving', () async {
    final s = session();
    add(s, 1);
    await repo.saveNotebook(note.copyWith(title: 'outside'));
    expect(await s.flush(), false);
    expect(await s.close(), false);
    final rescued = s.detachForRecovery();
    expect(rescued.pages.first.objects.length, 1);
    expect(s.unacknowledgedStrokes, 1);
    expect(repo.notebook(note.id)!.pages.first.objects, isEmpty);
    final next = session();
    expect(await next.close(), true);
    final archive = await repo.exportNotebookSnapshot(rescued);
    expect(archive, isNotEmpty);
    expect(() => s.beginInkStroke(note.pages.first.id), throwsStateError);
  });
  test('recovery transfer rejects active and inflight input; empty close fences later external writes', () async {
    final s = session();
    final active = s.beginInkStroke(note.pages.first.id)!;
    expect(s.detachForRecovery, throwsStateError);
    s.cancelInkStroke(active);
    add(s, 1);
    gate.blockNext();
    final release = gate.release!;
    final saving = s.flush();
    await gate.entered!.future;
    expect(s.detachForRecovery, throwsStateError);
    release.complete();
    expect(await saving, true);
    await repo.saveNotebook(
      repo.notebook(note.id)!.copyWith(title: 'later external'),
    );
    expect(await s.flush(), false);
    expect(await s.close(), false);
    expect(s.detachForRecovery().pages.first.objects.length, 1);
    expect(await session().close(), true);
  });

  test(
    'concurrent close shares one future and cannot release a replacement owner',
    () async {
      final s = session();
      add(s, 1);
      gate.blockNext();
      final release = gate.release!;
      final first = s.close(), second = s.close();
      expect(identical(first, second), true);
      await gate.entered!.future;
      expect(() => s.beginInkStroke(note.pages.first.id), throwsStateError);
      release.complete();
      expect(await first, true);
      expect(await second, true);
      final replacement = session();
      expect(await s.close(), true);
      expect(() => session(), throwsStateError);
      expect(await replacement.close(), true);
    },
  );
  test(
    'failed close retains owner and can explicitly retry without losing input',
    () async {
      final s = session();
      add(s, 1);
      final obstruction = await Directory('${dir.path}/index.json.pending')
          .create();
      expect(await s.close(), false);
      expect(s.unacknowledgedStrokes, 1);
      expect(() => session(), throwsStateError);
      await obstruction.delete();
      expect(await s.close(), true);
      expect(repo.notebook(note.id)!.pages.first.objects.length, 1);
    },
  );

  test('ten starts async save, input continues, active plus pending cap twenty; ack only captured', () async {
    final s = session();
    gate.blockNext();
    final release = gate.release!;
    for (var n = 0; n < 10; n++) {
      add(s, n);
    }
    final firstSave = s.currentSave!;
    await gate.entered!.future;
    for (var n = 10; n < 17; n++) {
      add(s, n);
    }
    final active = List.generate(
      3,
      (_) => s.beginInkStroke(note.pages.first.id)!,
    );
    expect(s.unacknowledgedStrokes, 20);
    expect(s.beginInkStroke(note.pages.first.id), isNull);
    var heartbeat = false;
    await Future<void>.delayed(Duration.zero, () {
      heartbeat = true;
    });
    expect(heartbeat, true);
    release.complete();
    expect(await firstSave, true);
    expect(s.unacknowledgedStrokes, 10);
    expect(s.activeStrokes, 3);
    expect(s.completedUnacknowledged, 7);
    for (final t in active) {
      s.cancelInkStroke(t);
    }
    expect(await s.flush(), true);
    expect(s.unacknowledgedStrokes, 0);
    expect(repo.notebook(note.id)!.pages.first.objects.length, 17);
    for (var n = 17; n < 27; n++) {
      add(s, n);
    }
    expect(await s.currentSave!, true);
    expect(await s.close(), true);
    final reopened = await LibraryRepository.open(
      store: await FileKeyValueStore.open(dir),
    );
    expect(reopened.notebook(note.id)!.pages.first.objects.length, 27);
    await reopened.close();
  });
  test('real write failure retains twenty slots and working ink, then explicit retry saves all', () async {
    final s = session();
    final obstacle = await Directory('${dir.path}/index.json.pending').create();
    for (var n = 0; n < 20; n++) {
      add(s, n);
    }
    expect(await s.currentSave!, false);
    expect(s.lastError, isNotNull);
    expect(s.unacknowledgedStrokes, 20);
    expect(s.beginInkStroke(note.pages.first.id), isNull);
    expect(s.workingNotebook.pages.first.objects.length, 20);
    expect(repo.notebook(note.id)!.pages.first.objects, isEmpty);
    await obstacle.delete();
    expect(await s.flush(), true);
    expect(s.unacknowledgedStrokes, 0);
    expect(await s.close(), true);
  });
  test('repository-wide ownership and typed single-ink validation retain or cancel active reservation', () async {
    final other = await repo.createNotebook('other');
    final s = session();
    expect(
      () => StrokeSaveSession.open(
        repo,
        other.id,
        enableExperimentalSession: true,
      ),
      throwsStateError,
    );
    final t = s.beginInkStroke(note.pages.first.id)!;
    expect(
      () => s.finishInkStroke(
        t,
        NoteObject(id: 'text', type: ObjectType.text, text: 'bulk'),
      ),
      throwsArgumentError,
    );
    expect(s.activeStrokes, 1);
    await expectLater(s.close(), throwsStateError);
    s.cancelInkStroke(t);
    expect(s.unacknowledgedStrokes, 0);
    expect(await s.close(), true);
    expect(
      await StrokeSaveSession.open(
        repo,
        other.id,
        enableExperimentalSession: true,
      ).close(),
      true,
    );
  });
  test(
    'queued external update cannot be overwritten by prechecked stale session',
    () async {
      final s = session();
      gate.blockNext();
      final release = gate.release!;
      final occupying = repo.saveSettings({'test': 'gate'});
      await gate.entered!.future;
      final external = repo.saveNotebook(
        note.copyWith(title: 'external winner'),
      );
      add(s, 1);
      final saving = s.flush();
      release.complete();
      await occupying;
      await external;
      expect(await saving, false);
      expect(s.unacknowledgedStrokes, 1);
      expect(s.lastError, isA<StoreConflictException>());
      expect(repo.notebook(note.id)!.title, 'external winner');
      expect(repo.notebook(note.id)!.pages.first.objects, isEmpty);
      final rescue = await repo.exportNotebookSnapshot(s.workingNotebook);
      expect(rescue, isNotEmpty);
    },
  );
  test(
    'queued replacement restore invalidates session before it can publish',
    () async {
      final backup = await repo.exportBackup();
      final s = session();
      gate.blockNext();
      final release = gate.release!;
      final occupying = repo.saveSettings({'test': 'gate'});
      await gate.entered!.future;
      final restoring = repo.restoreBackup(backup, replace: true);
      add(s, 1);
      final saving = s.flush();
      release.complete();
      await occupying;
      await restoring;
      expect(await saving, false);
      expect(s.unacknowledgedStrokes, 1);
      expect(repo.notebook(note.id)!.pages.first.objects, isEmpty);
    },
  );
}
