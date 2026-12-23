import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/platform/idle_library_maintenance.dart';

class _Probe extends ChangeNotifier implements LibraryRepository {
  var calls = 0;
  bool Function()? active;
  final pending = Completer<void>();
  @override
  bool get hasIdleWork => true;
  @override
  bool get isSaving => false;
  @override
  Future<bool> prepareIdleStep(bool Function() stillIdle) async {
    calls++;
    active = stillIdle;
    await pending.future;
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  testWidgets('maintenance yields to held pen, key, and background', (
    tester,
  ) async {
    final repo = _Probe();
    await tester.pumpWidget(
      IdleLibraryMaintenance(repository: repo, child: const SizedBox.expand()),
    );
    await tester.pump(const Duration(seconds: 4));
    final pen = await tester.startGesture(const Offset(20, 20));
    await tester.pump(const Duration(seconds: 6));
    expect(repo.calls, 0);
    await pen.up();
    await tester.pump(const Duration(seconds: 4));
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump(const Duration(seconds: 4));
    expect(repo.calls, 0);
    await tester.pump(const Duration(seconds: 1));
    expect(repo.calls, 1);
    expect(repo.active!(), isTrue);
    final next = await tester.startGesture(const Offset(10, 10));
    expect(repo.active!(), isFalse);
    repo.pending.complete();
    await next.up();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(seconds: 10));
    expect(repo.calls, 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(seconds: 5));
    expect(repo.calls, 2);
    await tester.pumpWidget(const SizedBox());
  });
}
