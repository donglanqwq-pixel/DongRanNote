import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/platform/close_guard.dart';

void main() {
  test(
    'browser pending checks track live work and are removed with routes',
    () {
      final registry = CloseGuardRegistry();
      var busy = false;
      final remove = registry.add(() {}, hasPendingChanges: () => busy);
      expect(registry.hasPendingChanges, isFalse);
      busy = true;
      expect(registry.hasPendingChanges, isTrue);
      busy = false;
      expect(registry.hasPendingChanges, isFalse);
      busy = true;
      remove();
      expect(registry.hasPendingChanges, isFalse);
    },
  );

  test(
    'close waits for a route save before permitting the next guard',
    () async {
      final registry = CloseGuardRegistry();
      final saving = Completer<void>();
      var finished = false;
      registry.add(() => saving.future);
      registry.add(() => finished = true);
      final close = registry.prepareToClose();
      await Future<void>.delayed(Duration.zero);
      expect(finished, isFalse);
      saving.complete();
      await close;
      expect(finished, isTrue);
    },
  );

  test('failed save rejects close and permits a later retry', () async {
    final registry = CloseGuardRegistry();
    var failed = true;
    registry.add(() {
      if (failed) throw StateError('disk full');
    });
    await expectLater(registry.prepareToClose(), throwsStateError);
    failed = false;
    await registry.prepareToClose();
  });

  test('a route disposed during a pending save is not called later', () async {
    final registry = CloseGuardRegistry();
    final saving = Completer<void>();
    registry.add(() => saving.future);
    final remove = registry.add(() => throw StateError('disposed route'));
    final close = registry.prepareToClose();
    remove();
    remove();
    saving.complete();
    await close;
  });
}
