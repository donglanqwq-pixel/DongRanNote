import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/note_sync_editor_guard.dart';

void main() {
  test(
    'multi-notebook transaction saves every owner and reloads after one apply',
    () async {
      final guard = NoteSyncEditorGuard.forRepository(Object());
      final events = <String>[];
      final a = guard.register('a', (apply) async {
        events.add('save-a');
        await apply();
        events.add('reload-a');
      });
      final b = guard.register('b', (apply) async {
        events.add('save-b');
        await apply();
        events.add('reload-b');
      });
      expect(
        await guard.withSavedEditors(['b', 'a', 'a'], () async {
          events.add('apply');
          return 7;
        }),
        7,
      );
      expect(events, ['save-a', 'save-b', 'apply', 'reload-b', 'reload-a']);
      a();
      b();
    },
  );
  test(
    'opening waits for admitted apply and defers later apply until mounted',
    () async {
      final guard = NoteSyncEditorGuard.forRepository(Object());
      final release = Completer<void>();
      final admitted = guard.withSavedEditor('note', () => release.future);
      await Future<void>.delayed(Duration.zero);
      final opening = guard.beginOpening('note');
      var ready = false;
      final readyFuture = opening.ready.then((_) => ready = true);
      final deferred = expectLater(
        guard.withSavedEditor(
          'note',
          () async => fail('opening must own the note'),
        ),
        throwsA(isA<NoteSyncEditorBusyException>()),
      );
      await Future<void>.delayed(Duration.zero);
      expect(ready, isFalse);
      release.complete();
      await admitted;
      await readyFuture;
      await deferred;
      var saved = false;
      final remove = guard.register('note', (apply) async {
        saved = true;
        await apply();
      });
      opening.close();
      opening.close();
      await guard.withSavedEditor('note', () async {});
      expect(saved, isTrue);
      remove();
    },
  );
  test(
    'editor save precedes apply and a failed operation releases the queue',
    () async {
      final guard = NoteSyncEditorGuard.forRepository(Object());
      final saved = Completer<void>();
      final events = <String>[];
      final remove = guard.register('note', (apply) async {
        await saved.future;
        events.add('saved');
        await apply();
        events.add('reloaded');
      });
      final first = guard.withSavedEditor('note', () async {
        events.add('apply');
        return 7;
      });
      await Future<void>.delayed(Duration.zero);
      expect(events, isEmpty);
      saved.complete();
      expect(await first, 7);
      expect(events, ['saved', 'apply', 'reloaded']);
      await expectLater(
        guard.withSavedEditor(
          'note',
          () async => throw StateError('disk full'),
        ),
        throwsStateError,
      );
      remove();
      expect(await guard.withSavedEditor('note', () async => 9), 9);
    },
  );

  test(
    'multiple editor owners defer without invoking business apply',
    () async {
      final guard = NoteSyncEditorGuard.forRepository(Object());
      final first = guard.register('note', (apply) => apply());
      final second = guard.register('note', (apply) => apply());
      var applied = false;
      await expectLater(
        guard.withSavedEditor('note', () async {
          applied = true;
        }),
        throwsA(isA<NoteSyncEditorBusyException>()),
      );
      expect(applied, isFalse);
      first();
      second();
      await guard.withSavedEditor('note', () async {
        applied = true;
      });
      expect(applied, isTrue);
    },
  );
}
