import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/note_busy_overlay.dart';
import 'package:lightweight_notes/ui/note_startup.dart';

class _CloseTrackingStore extends MemoryKeyValueStore {
  int closes = 0;
  @override
  Future<void> close() async {
    closes++;
  }
}

Future<void> _transition(WidgetTester tester) async {
  // Real frames include the ticker's initial timestamp and the zero-opacity
  // replacement frame in addition to the 120ms/180ms animation durations.
  for (var i = 0; i < 26; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

Widget _ready(LibraryRepository repository, {VoidCallback? onTap}) =>
    MaterialApp(
      home: Scaffold(
        body: TextButton(
          onPressed: onTap ?? () {},
          child: const Text('笔记库已打开'),
        ),
      ),
    );

Future<void> _drainRealCompletion(WidgetTester tester) async {
  // Storage futures originate in runAsync. Let their real-zone continuation
  // run, then flush the widget zone that receives its completion.
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pump();
}

void _startupTest(String name, Future<void> Function(WidgetTester) body) =>
    testWidgets(name, body, timeout: const Timeout(Duration(seconds: 60)));

void main() {
  _startupTest(
    'paints busy loading before invoking even a synchronous opener',
    (tester) async {
      final pending = Completer<LibraryRepository>();
      var opens = 0;
      await tester.pumpWidget(
        NoteStartup(
          openRepository: () {
            opens++;
            return pending.future;
          },
          builder: _ready,
        ),
      );
      expect(opens, 0);
      expect(find.byType(NoteBusyOverlay), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 16));
      expect(opens, 1);
      final opacity = tester.widget<Opacity>(
        find
            .ancestor(of: find.text('正在打开笔记库'), matching: find.byType(Opacity))
            .first,
      );
      expect(opacity.opacity, greaterThan(0));
      await tester.pumpWidget(const SizedBox());
      final store = _CloseTrackingStore();
      final repository = (await tester.runAsync(
        () => LibraryRepository.open(store: store),
      ))!;
      pending.complete(repository);
      await tester.pump();
      await _drainRealCompletion(tester);
      expect(store.closes, 1);
    },
  );

  _startupTest('successful handoff, gated controls', (tester) async {
    final repository = (await tester.runAsync(
      () => LibraryRepository.open(store: MemoryKeyValueStore()),
    ))!;
    addTearDown(() => tester.runAsync(repository.close));
    final pending = Completer<LibraryRepository>();
    var readyCalls = 0;
    var libraryBuilds = 0;
    var taps = 0;
    await tester.pumpWidget(
      NoteStartup(
        openRepository: () => pending.future,
        onReady: (value) {
          expect(value, same(repository));
          readyCalls++;
        },
        builder: (value) {
          libraryBuilds++;
          return _ready(value, onTap: () => taps++);
        },
      ),
    );
    await tester.pump(const Duration(milliseconds: 16));
    pending.complete(repository);
    await tester.pump();
    expect(find.byType(MaterialApp), findsOneWidget);

    final opacity =
        tester.widget<FadeTransition>(find.byType(FadeTransition).first).opacity
            as CurvedAnimation;
    final controller = opacity.parent as AnimationController;
    expect(controller.duration, const Duration(milliseconds: 180));
    expect(controller.reverseDuration, const Duration(milliseconds: 120));
    var elapsed = 0;
    var prior = opacity.value;
    while (readyCalls == 0 && elapsed < 176) {
      await tester.pump(const Duration(milliseconds: 16));
      elapsed += 16;
      expect(find.byType(MaterialApp), findsOneWidget);
      expect(opacity.value, lessThanOrEqualTo(prior));
      prior = opacity.value;
    }
    expect(elapsed, inInclusiveRange(120, 160));
    expect(opacity.value, 0);
    expect(find.text('笔记库已打开'), findsOneWidget);
    final gate = tester.widget<IgnorePointer>(
      find
          .ancestor(
            of: find.byType(FadeTransition).first,
            matching: find.byType(IgnorePointer),
          )
          .first,
    );
    expect(gate.ignoring, isTrue);
    expect(
      tester.widget<ExcludeFocus>(find.byType(ExcludeFocus).first).excluding,
      isTrue,
    );
    expect(
      tester
          .widget<ExcludeSemantics>(find.byType(ExcludeSemantics).first)
          .excluding,
      isTrue,
    );
    await tester.tap(find.text('笔记库已打开'), warnIfMissed: false);
    expect(taps, 0);

    await _transition(tester);
    expect(readyCalls, 1);
    expect(libraryBuilds, 1);
    expect(find.byType(MaterialApp), findsOneWidget);
    await tester.tap(find.text('笔记库已打开'));
    expect(taps, 1);
    await tester.pumpWidget(const SizedBox());
  });

  _startupTest('open failure retries once without replacing stored data', (
    tester,
  ) async {
    final store = MemoryKeyValueStore();
    final repository = (await tester.runAsync(
      () => LibraryRepository.open(store: store),
    ))!;
    addTearDown(() => tester.runAsync(repository.close));
    final first = Completer<LibraryRepository>();
    final second = Completer<LibraryRepository>();
    var opens = 0;
    await tester.pumpWidget(
      NoteStartup(
        openRepository: () => ++opens == 1 ? first.future : second.future,
        builder: _ready,
      ),
    );
    await tester.pump(const Duration(milliseconds: 16));
    first.completeError(StateError('磁盘暂时不可用'));
    await _transition(tester);
    expect(find.text('本地笔记库无法打开'), findsOneWidget);
    expect(find.textContaining('磁盘暂时不可用'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    final commits = store.commitCount;
    await tester.tap(find.text('重试'));
    await tester.tap(find.text('重试'), warnIfMissed: false);
    await _transition(tester);
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 16));
    expect(opens, 2);
    expect(store.commitCount, commits);
    second.complete(repository);
    await _transition(tester);
    expect(find.text('笔记库已打开'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  _startupTest('rebuilding preserves an in-flight startup transition', (
    tester,
  ) async {
    final repository = (await tester.runAsync(
      () => LibraryRepository.open(store: MemoryKeyValueStore()),
    ))!;
    addTearDown(() => tester.runAsync(repository.close));
    final pending = Completer<LibraryRepository>();
    await tester.pumpWidget(
      NoteStartup(openRepository: () => pending.future, builder: _ready),
    );
    await tester.pump(const Duration(milliseconds: 16));
    pending.complete(repository);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));

    await tester.pumpWidget(
      NoteStartup(openRepository: () => pending.future, builder: _ready),
    );
    expect(find.byType(NoteBusyOverlay), findsOneWidget);
    await _transition(tester);
    await tester.tap(find.text('笔记库已打开'));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  _startupTest(
    'dispose during fade closes an unhanded repository and cancels safely',
    (tester) async {
      final store = _CloseTrackingStore();
      final repository = (await tester.runAsync(
        () => LibraryRepository.open(store: store),
      ))!;
      final pending = Completer<LibraryRepository>();
      await tester.pumpWidget(
        NoteStartup(openRepository: () => pending.future, builder: _ready),
      );
      await tester.pump(const Duration(milliseconds: 16));
      pending.complete(repository);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      await _drainRealCompletion(tester);
      expect(store.closes, 1);
      expect(tester.takeException(), isNull);
    },
  );
}
