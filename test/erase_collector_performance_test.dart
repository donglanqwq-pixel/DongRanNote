import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/erase_dataset.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/erase_dataset_dialog.dart';

EraseTestRow fixture() => EraseTestRow()
  ..addOriginal([
    for (var i = 0; i < 600; i++) InkPoint(20 + i / 2, 60, time: i.toDouble()),
  ], const BrushPreset());

class CountingStore extends MemoryKeyValueStore {
  int saves = 0;
  @override
  Future<void> commit(
    Map<String, Uint8List> writes, {
    Set<String> deletes = const {},
  }) {
    if (writes.containsKey(eraseTestStoreKey)) saves++;
    return super.commit(writes, deletes: deletes);
  }
}

class HeldSaveStore extends MemoryKeyValueStore {
  final gate = Completer<void>();
  final entered = Completer<void>();
  @override
  Future<void> commit(
    Map<String, Uint8List> writes, {
    Set<String> deletes = const {},
  }) async {
    if (writes.containsKey(eraseTestStoreKey)) {
      if (!entered.isCompleted) entered.complete();
      await gate.future;
    }
    await super.commit(writes, deletes: deletes);
  }
}

Future<void> settleSave(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pumpAndSettle();
}

void main() {
  test(
    'cooperative bytes match schema and snapshot geometry across yields',
    () async {
      final row = fixture();
      final book = EraseTestBook(rows: [row]);
      final before = jsonDecode(utf8.decode(book.bytes()));
      var yields = 0;
      final encoded = await book.bytesCooperatively(
        yieldControl: () async {
          if (yields++ == 0) row.undoOriginal();
        },
      );
      expect(yields, greaterThan(0));
      expect(jsonDecode(utf8.decode(encoded)), before);
      expect(row.original, isEmpty);
    },
  );

  test('structural snapshot keeps undo and template lists independent', () {
    final row = fixture();
    final edit = EraseTestAction(
      points: const [InkPoint(100, 20), InkPoint(100, 200)],
      mode: EraseTestMode.partial,
    );
    row.addExpectedEdit(edit);
    final snapshot = row.snapshot();
    final expected = jsonEncode(snapshot.toJson(0));
    row.undoExpected();
    expect(jsonEncode(snapshot.toJson(0)), expected);
    expect(snapshot.canUndoExpected, isTrue);
    final copy = row.copyOriginalTemplate();
    expect(identical(copy.original.first, row.original.first), isTrue);
    copy.undoOriginal();
    expect(row.original, hasLength(1));
  });

  testWidgets(
    'delete last sample and undo restores content; rapid input coalesces saves',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = CountingStore();
      final repo = await LibraryRepository.open(store: store);
      await tester.pumpWidget(
        MaterialApp(home: EraseDatasetScreen(repository: repo)),
      );
      await tester.pumpAndSettle();
      final cell = find.byKey(const ValueKey('cell-0-0'));
      for (var i = 0; i < 5; i++) {
        await tester.dragFrom(
          tester.getTopLeft(cell) + Offset(30, 30 + i * 20),
          const Offset(160, 0),
        );
        await tester.pump();
      }
      expect(store.saves, 0);
      await settleSave(tester);
      expect(store.saves, 1);
      expect(
        EraseTestBook.fromBytes((await repo.readEraseTestBook())!)
            .rows
            .single
            .original,
        hasLength(5),
      );
      await tester.tap(find.text('删除此行'));
      await settleSave(tester);
      expect(
        EraseTestBook.fromBytes((await repo.readEraseTestBook())!)
            .rows
            .single
            .original,
        isEmpty,
      );
      await tester.tap(find.text('撤销删行'));
      await settleSave(tester);
      expect(
        EraseTestBook.fromBytes((await repo.readEraseTestBook())!)
            .rows
            .single
            .original,
        hasLength(5),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('rejected input preserves last-row deletion undo identity', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = MemoryKeyValueStore();
    await store.commit({
      eraseTestStoreKey: EraseTestBook(rows: [fixture()]).bytes(),
    });
    final repo = await LibraryRepository.open(store: store);
    await tester.pumpWidget(
      MaterialApp(home: EraseDatasetScreen(repository: repo)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除此行'));
    await settleSave(tester);
    // There is no original in the replacement blank row: this operation fails.
    final middle = find.byKey(const ValueKey('cell-0-1'));
    await tester.dragFrom(
      tester.getTopLeft(middle) + const Offset(30, 40),
      const Offset(100, 0),
    );
    await tester.pump();
    await tester.tap(find.text('撤销删行'));
    await settleSave(tester);
    final restored = EraseTestBook.fromBytes((await repo.readEraseTestBook())!);
    expect(restored.rows, hasLength(1));
    expect(restored.rows.single.original, hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('deleting while a stroke is active does not discard it', (
    tester,
  ) async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    await tester.pumpWidget(
      MaterialApp(home: EraseDatasetScreen(repository: repo)),
    );
    await tester.pumpAndSettle();
    final cell = find.byKey(const ValueKey('cell-0-0'));
    final gesture = await tester.startGesture(
      tester.getTopLeft(cell) + const Offset(30, 40),
    );
    await gesture.moveBy(const Offset(100, 0));
    final delete = find.widgetWithText(TextButton, '删除此行');
    tester.widget<TextButton>(delete).onPressed!();
    await tester.pump();
    expect(find.text('请先抬笔，再删除这一行。'), findsOneWidget);
    await gesture.up();
    await settleSave(tester);
    expect(
      EraseTestBook.fromBytes((await repo.readEraseTestBook())!)
          .rows
          .single
          .original,
      hasLength(1),
    );
    expect(find.text('撤销删行'), findsNothing);
  });

  testWidgets(
    'large 14-row book retains rapid alternating strokes while saving',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final rows = [
        for (var row = 0; row < 14; row++)
          EraseTestRow()..addOriginal([
            for (var i = 0; i < 3000; i++)
              InkPoint(
                20 + (i % 300),
                30 + (i ~/ 300) * 10,
                time: i.toDouble(),
              ),
          ], const BrushPreset()),
      ];
      final store = CountingStore();
      await store.commit({
        eraseTestStoreKey: EraseTestBook(rows: rows).bytes(),
      });
      store.saves = 0;
      final repo = await LibraryRepository.open(store: store);
      await tester.pumpWidget(
        MaterialApp(home: EraseDatasetScreen(repository: repo)),
      );
      await tester.pumpAndSettle();
      final cell = find.byKey(const ValueKey('cell-0-0'));
      for (var i = 0; i < 24; i++) {
        await tester.dragFrom(
          tester.getTopLeft(cell) + const Offset(40, 40),
          i.isEven ? const Offset(140, 0) : const Offset(0, 140),
        );
        await tester.pump();
      }
      await settleSave(tester);
      final restored = EraseTestBook.fromBytes(
        (await repo.readEraseTestBook())!,
      );
      expect(restored.rows, hasLength(14));
      expect(restored.rows.first.original, hasLength(25));
      expect(
        restored.rows.skip(1).every((row) => row.original.length == 1),
        isTrue,
      );
      expect(store.saves, lessThan(24));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('static background painter is unchanged during pointer motion', (
    tester,
  ) async {
    final store = MemoryKeyValueStore();
    await store.commit({
      eraseTestStoreKey: EraseTestBook(rows: [fixture()]).bytes(),
    });
    final repo = await LibraryRepository.open(store: store);
    await tester.pumpWidget(
      MaterialApp(home: EraseDatasetScreen(repository: repo)),
    );
    await tester.pumpAndSettle();
    final cell = find.byKey(const ValueKey('cell-0-0'));
    final baseFinder = find
        .descendant(of: cell, matching: find.byType(CustomPaint))
        .first;
    final before = tester.widget<CustomPaint>(baseFinder).painter;
    final gesture = await tester.startGesture(
      tester.getTopLeft(cell) + const Offset(30, 90),
    );
    await gesture.moveBy(const Offset(120, 0));
    await tester.pump();
    expect(
      identical(tester.widget<CustomPaint>(baseFinder).painter, before),
      isTrue,
    );
    await gesture.up();
    await settleSave(tester);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'exit waits for active pointer and later drains completed stroke',
    (tester) async {
      final store = MemoryKeyValueStore();
      final repo = await LibraryRepository.open(store: store);
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => showEraseDatasetDialog(context, repo),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      final cell = find.byKey(const ValueKey('cell-0-0'));
      final gesture = await tester.startGesture(
        tester.getTopLeft(cell) + const Offset(30, 40),
      );
      await gesture.moveBy(const Offset(100, 0));
      await tester.pump();
      tester.widget<IconButton>(find.byType(IconButton).first).onPressed!();
      await tester.pump();
      expect(find.byType(EraseDatasetScreen), findsOneWidget);
      expect(find.text('请先抬笔，完成这一笔后再离开。'), findsOneWidget);
      await gesture.up();
      await tester.pump();
      tester.widget<IconButton>(find.byType(IconButton).first).onPressed!();
      await settleSave(tester);
      expect(find.byType(EraseDatasetScreen), findsNothing);
      expect(
        EraseTestBook.fromBytes((await repo.readEraseTestBook())!)
            .rows
            .single
            .original,
        hasLength(1),
      );
    },
  );

  testWidgets('new down during an awaited exit save keeps the collector open', (
    tester,
  ) async {
    final store = HeldSaveStore();
    final repo = await LibraryRepository.open(store: store);
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => showEraseDatasetDialog(context, repo),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    final cell = find.byKey(const ValueKey('cell-0-0'));
    await tester.dragFrom(
      tester.getTopLeft(cell) + const Offset(30, 40),
      const Offset(100, 0),
    );
    await tester.pump(const Duration(milliseconds: 500));
    for (var i = 0; i < 100 && !store.entered.isCompleted; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(store.entered.isCompleted, isTrue);
    tester.widget<IconButton>(find.byType(IconButton).first).onPressed!();
    await tester.pump();
    final next = await tester.startGesture(
      tester.getTopLeft(cell) + const Offset(30, 90),
    );
    await next.moveBy(const Offset(100, 0));
    store.gate.complete();
    await tester.pumpAndSettle();
    expect(find.byType(EraseDatasetScreen), findsOneWidget);
    await next.up();
    await settleSave(tester);
    expect(
      EraseTestBook.fromBytes((await repo.readEraseTestBook())!)
          .rows
          .single
          .original,
      hasLength(2),
    );
  });
}
