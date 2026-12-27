import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/notebook_editor_guard.dart';

void main() {
  test(
    'local window saves precede publication and release after failure',
    () async {
      final guard = NotebookEditorGuard.forRepository(Object());
      final events = <String>[];
      final releaseEditor = guard.register('n', (apply) async {
        events.add('save');
        final stopWatching = guard.watchPublication(
          'n',
          () => events.add('publish'),
        );
        try {
          await apply();
        } finally {
          stopWatching();
        }
      });
      await expectLater(
        guard.withSavedEditors(['n'], () async {
          guard.beforePublish(['n']);
          throw StateError('failed write');
        }),
        throwsStateError,
      );
      await guard.withSavedEditors(['n'], () async {
        guard.beforePublish(['n']);
        events.add('write');
      });
      expect(events, ['save', 'publish', 'save', 'publish', 'write']);
      releaseEditor();
    },
  );

  test(
    'opening reservations defer local updates without consuming them',
    () async {
      final guard = NotebookEditorGuard.forRepository(Object());
      final opening = guard.beginOpening('n');
      await opening.ready;
      var writes = 0;
      await expectLater(
        guard.withSavedEditors(['n'], () async => writes++),
        throwsA(isA<NotebookEditorBusyException>()),
      );
      expect(writes, 0);
      opening.close();
      await guard.withSavedEditors(['n'], () async => writes++);
      expect(writes, 1);
    },
  );

  test('opening waits for the admitted local update to finish', () async {
    final guard = NotebookEditorGuard.forRepository(Object());
    final gate = Completer<void>();
    final admitted = Completer<void>();
    final write = guard.withSavedEditors(['n'], () async {
      admitted.complete();
      await gate.future;
    });
    await admitted.future;
    final opening = guard.beginOpening('n');
    var ready = false;
    final waiting = opening.ready.then((_) => ready = true);
    await Future<void>.delayed(Duration.zero);
    expect(ready, isFalse);
    gate.complete();
    await write;
    await waiting;
    expect(ready, isTrue);
    opening.close();
  });
}
