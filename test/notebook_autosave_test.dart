import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/notebook_autosave.dart';

void main() {
  final base = Notebook.blank(title: 'original');

  testWidgets(
    'dirty age is measured from the first edit, with no idle writes',
    (tester) async {
      final writes = <String>[];
      final queue = NotebookAutosave(
        save: (n) async => writes.add(n.title),
        onErrorChanged: (_) {},
      );
      queue.schedule(base);
      await tester.pump(const Duration(seconds: 119));
      queue.schedule(base.copyWith(title: 'latest'));
      expect(writes, isEmpty);
      await tester.pump(const Duration(seconds: 1));
      expect(writes, ['latest']);
      await tester.pump(const Duration(minutes: 8));
      expect(writes, ['latest']);
      expect(queue.hasPendingChanges, isFalse);
    },
  );

  testWidgets(
    '64 operations trigger one checkpoint outside the input callback',
    (tester) async {
      final writes = <String>[];
      final queue = NotebookAutosave(
        save: (n) async => writes.add(n.title),
        onErrorChanged: (_) {},
      );
      for (var i = 1; i <= 63; i++) {
        queue.schedule(base.copyWith(title: '$i'));
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(writes, isEmpty);
      queue.schedule(base.copyWith(title: '64'));
      expect(writes, isEmpty);
      await tester.pump(Duration.zero);
      expect(writes, ['64']);
      queue.schedule(base);
      await tester.pump(const Duration(seconds: 1));
      expect(writes, ['64']);
      await queue.flush();
      expect(writes, ['64', 'original']);
    },
  );

  testWidgets(
    'the 65th edit survives a timed checkpoint and keeps its dirty deadline',
    (tester) async {
      final firstWrite = Completer<void>();
      final writes = <String>[];
      final queue = NotebookAutosave(
        save: (note) async {
          writes.add(note.title);
          if (writes.length == 1) await firstWrite.future;
        },
        onErrorChanged: (_) {},
      );
      for (var i = 1; i <= 64; i++) {
        queue.schedule(base.copyWith(title: '$i'));
      }
      await tester.pump(Duration.zero);
      expect(writes, ['64']);
      queue.schedule(base.copyWith(title: '65'));
      firstWrite.complete();
      await tester.pump();
      expect(writes, ['64']);
      expect(queue.hasPendingChanges, isTrue);
      await tester.pump(const Duration(minutes: 2));
      expect(writes, ['64', '65']);
      expect(queue.hasPendingChanges, isFalse);
    },
  );

  test(
    'a hundred edits keep one in-flight state and only the latest pending',
    () async {
      final writes = <Notebook>[];
      final gates = <Completer<void>>[];
      final errors = <Object?>[];
      final queue = NotebookAutosave(
        save: (note) {
          writes.add(note);
          final gate = Completer<void>();
          gates.add(gate);
          return gate.future;
        },
        onErrorChanged: errors.add,
      );
      queue.schedule(base.copyWith(title: 'first'));
      final checkpoint = queue.flush();
      for (var i = 0; i < 100; i++) {
        queue.schedule(base.copyWith(title: 'edit-$i'));
      }
      expect(writes.map((n) => n.title), ['first']);
      expect(queue.hasPendingChanges, isTrue);
      var flushed = false;
      final waiting = queue.flush().then((_) => flushed = true);
      gates.first.complete();
      await Future<void>.delayed(Duration.zero);
      expect(writes.map((n) => n.title), ['first', 'edit-99']);
      expect(flushed, isFalse);
      gates.last.complete();
      await waiting;
      await checkpoint;
      expect(queue.hasPendingChanges, isFalse);
      expect(errors, [null, null]);
    },
  );

  test(
    'undo supersedes pending copies before the first write finishes',
    () async {
      final writes = <Notebook>[];
      final gate = Completer<void>();
      final queue = NotebookAutosave(
        save: (note) async {
          writes.add(note);
          if (writes.length == 1) await gate.future;
        },
        onErrorChanged: (_) {},
      );
      queue.schedule(base.copyWith(title: 'copy-1'));
      final checkpoint = queue.flush();
      queue.schedule(base.copyWith(title: 'copy-2'));
      queue.schedule(base.copyWith(title: 'copy-3'));
      queue.schedule(base);
      gate.complete();
      await queue.flush();
      await checkpoint;
      expect(writes.map((n) => n.title), ['copy-1', 'original']);
      expect(identical(writes.last, base), isTrue);
    },
  );

  test('failed latest state blocks flush, retains edits, and retries only on request', () async {
    var calls = 0, fail = true;
    final queue = NotebookAutosave(
      save: (_) async {
        calls++;
        if (fail) throw StateError('disk full');
      },
      onErrorChanged: (_) {},
    );
    queue.schedule(base);
    await expectLater(queue.flush(), throwsStateError);
    expect(queue.hasPendingChanges, isTrue);
    await queue.settle();
    await expectLater(queue.flush(), throwsStateError);
    expect(calls, 1);
    fail = false;
    queue.schedule(base);
    await queue.flush();
    expect(calls, 2);
    expect(queue.hasPendingChanges, isFalse);
  });

  test(
    'newer pending edit gets its own attempt after an older state fails',
    () async {
      final gate = Completer<void>();
      final writes = <String>[];
      final errors = <Object?>[];
      final queue = NotebookAutosave(
        save: (note) async {
          writes.add(note.title);
          if (writes.length == 1) await gate.future;
        },
        onErrorChanged: errors.add,
      );
      queue.schedule(base.copyWith(title: 'old'));
      final checkpoint = queue.flush();
      queue.schedule(base.copyWith(title: 'latest'));
      gate.completeError(StateError('transient write failure'));
      await queue.flush();
      await checkpoint;
      expect(writes, ['old', 'latest']);
      expect(errors.first, isA<StateError>());
      expect(errors.last, isNull);
      expect(queue.hasPendingChanges, isFalse);
    },
  );

  test(
    'simultaneous durability barriers include edits admitted during a write',
    () async {
      final gates = <Completer<void>>[];
      final queue = NotebookAutosave(
        save: (_) {
          final gate = Completer<void>();
          gates.add(gate);
          return gate.future;
        },
        onErrorChanged: (_) {},
      );
      queue.schedule(base);
      var finished = 0;
      final a = queue.flush().then((_) => finished++);
      final b = queue.flush().then((_) => finished++);
      queue.schedule(base.copyWith(title: 'new'));
      gates.first.complete();
      await Future<void>.delayed(Duration.zero);
      expect(finished, 0);
      gates.last.complete();
      await Future.wait([a, b]);
      expect(finished, 2);
    },
  );

  test(
    'edits enqueued by a completion callback are drained before flush returns',
    () async {
      final writes = <String>[];
      late NotebookAutosave queue;
      queue = NotebookAutosave(
        save: (note) async => writes.add(note.title),
        onErrorChanged: (_) {
          if (writes.length == 1) {
            queue.schedule(base.copyWith(title: 'callback edit'));
          }
        },
      );
      queue.schedule(base);
      await queue.flush();
      expect(writes, ['original', 'callback edit']);
      expect(queue.hasPendingChanges, isFalse);
    },
  );
}
