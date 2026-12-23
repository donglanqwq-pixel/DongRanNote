import 'support/font_fixtures.dart';

import 'dart:convert';
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/erase_dataset.dart';
import 'package:lightweight_notes/platform/storage_io.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/erase_dataset_dialog.dart';

const brush = BrushPreset(kind: BrushKind.ballpoint, width: 3);
List<InkPoint> line(double y) => [
  InkPoint(30, y, time: 1, pressure: .2, tilt: .3, orientation: .4),
  InkPoint(230, y, time: 7, pressure: .8),
];
EraseTestAction action(EraseTestMode mode) => EraseTestAction(
  points: const [InkPoint(100, 20), InkPoint(100, 180)],
  mode: mode,
  radius: 10,
  brush: brush,
  elapsedMicros: 1234,
);
List<Object?> geometry(List<NoteObject> objects) => objects.map((o) {
  final j = o.toJson()..remove('id');
  return j;
}).toList();

class _Picker extends FilePicker {
  Uint8List? captured;
  String? result;
  bool fail = false;
  @override
  Future<String?> saveFile({
    String? dialogTitle,
    String? fileName,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Uint8List? bytes,
    bool lockParentWindow = false,
  }) async {
    captured = bytes;
    if (fail) throw StateError('save failed');
    return result;
  }
}

class _HeldStore extends MemoryKeyValueStore {
  final gate = Completer<void>();
  @override
  Future<void> commit(
    Map<String, Uint8List> writes, {
    Set<String> deletes = const {},
  }) async {
    await gate.future;
    return super.commit(writes, deletes: deletes);
  }
}

Future<void> settleCollector(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pumpAndSettle();
}

void main() {
  for (final brightness in Brightness.values) {
    testWidgets('test-book selectors use glass ${brightness.name}', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.runAsync(() async {
        await (FontLoader('NotoSansSC')
              ..addFont(loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf')))
            .load();
        await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
              rootBundle.load(
                'packages/lucide_icons_flutter/assets/lucide.ttf',
              ),
            ))
            .load();
      });
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final boundary = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildNoteTheme(brightness),
            builder: (_, child) => MediaQuery(
              data: const MediaQueryData(
                size: Size(390, 1100),
                padding: EdgeInsets.only(top: 24, bottom: 20),
                textScaler: TextScaler.linear(1.6),
              ),
              child: child!,
            ),
            home: EraseDatasetScreen(repository: repo),
          ),
        ),
      );
      await settleCollector(tester);
      Future<void> capture(String kind) => tester.runAsync(() async {
        final image =
            await (boundary.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary)
                .toImage();
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        final file = File(
          'artifacts/reports/verification/default-actions/test-book-$kind-${brightness.name}.png',
        );
        await file.parent.create(recursive: true);
        await file.writeAsBytes(data!.buffer.asUint8List());
        image.dispose();
      });
      await tester.ensureVisible(find.byTooltip('原迹笔型'));
      await tester.tap(find.byTooltip('原迹笔型'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('note-command-menu-entries')),
        findsOneWidget,
      );
      await capture('brush');
      await tester.tap(find.text('原迹：铅笔'));
      await tester.pumpAndSettle();
      final state = tester.state(find.byType(EraseDatasetScreen)) as dynamic;
      expect((state.brush as BrushPreset).kind, BrushKind.pencil);
      await tester.ensureVisible(find.byTooltip('右格操作'));
      await tester.tap(find.byTooltip('右格操作'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('note-command-menu-entries')),
        findsOneWidget,
      );
      await capture('mode');
      await tester.tap(find.text('右格：圈选删除'));
      await tester.pumpAndSettle();
      expect(state.expectedMode, EraseTestMode.lasso);
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    });
  }

  testWidgets(
    'test input rejects duplicate and stale events but preserves same-time distinct samples',
    (tester) async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      await tester.pumpWidget(
        MaterialApp(home: EraseDatasetScreen(repository: repo)),
      );
      await settleCollector(tester);
      final cell = find.byKey(const ValueKey('cell-0-0'));
      final listener = tester
          .widgetList<Listener>(
            find.descendant(of: cell, matching: find.byType(Listener)),
          )
          .firstWhere((w) => w.onPointerMove != null && w.onPointerUp != null);
      listener.onPointerDown!(
        const PointerDownEvent(
          pointer: 1,
          position: Offset(20, 20),
          timeStamp: Duration(milliseconds: 10),
        ),
      );
      for (var i = 0; i < 20; i++) {
        listener.onPointerMove!(
          const PointerMoveEvent(
            pointer: 1,
            position: Offset(20, 20),
            timeStamp: Duration(milliseconds: 10),
          ),
        );
      }
      listener.onPointerMove!(
        const PointerMoveEvent(
          pointer: 1,
          position: Offset(40, 20),
          timeStamp: Duration(milliseconds: 10),
        ),
      );
      listener.onPointerMove!(
        const PointerMoveEvent(
          pointer: 1,
          position: Offset(60, 20),
          timeStamp: Duration(milliseconds: 9),
        ),
      );
      listener.onPointerMove!(
        const PointerMoveEvent(
          pointer: 1,
          position: Offset(40, 20),
          timeStamp: Duration(milliseconds: 11),
        ),
      );
      listener.onPointerUp!(
        const PointerUpEvent(
          pointer: 1,
          position: Offset(40, 20),
          timeStamp: Duration(milliseconds: 11),
        ),
      );
      await settleCollector(tester);
      final book = EraseTestBook.fromBytes((await repo.readEraseTestBook())!);
      final points = book.rows.single.original.single.points;
      expect(points, hasLength(3));
      expect(points.map((p) => p.time), [10, 10, 11]);
      expect(points.map((p) => p.x), [0, 20, 20]);
    },
  );

  testWidgets(
    'queued save never blocks rapid strokes and template copies remain independent',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = _HeldStore()..failNextCommit = true;
      final repo = await LibraryRepository.open(store: store);
      await tester.pumpWidget(
        MaterialApp(home: EraseDatasetScreen(repository: repo)),
      );
      await settleCollector(tester);
      final cell = find.byKey(const ValueKey('cell-0-0'));
      for (var i = 0; i < 5; i++) {
        await tester.dragFrom(
          tester.getTopLeft(cell) + Offset(30, 30 + i * 30),
          const Offset(200, 0),
        );
        await tester.pump();
      }
      expect(await store.read(eraseTestStoreKey), isNull);
      store.gate.complete();
      await settleCollector(tester);
      await tester.tap(find.text('重试保存'));
      await settleCollector(tester);
      var book = EraseTestBook.fromBytes((await repo.readEraseTestBook())!);
      expect(book.rows.single.original, hasLength(5));
      expect(find.text('已保存'), findsOneWidget);
      expect(find.byType(MaterialBanner), findsNothing);
      expect(find.text('测试本未保存，请重试或导出后再离开。'), findsNothing);
      await tester.tap(find.text('复用原迹').first);
      await settleCollector(tester);
      await tester.tap(find.text('复用原迹').first);
      await settleCollector(tester);
      book = EraseTestBook.fromBytes((await repo.readEraseTestBook())!);
      expect(book.rows, hasLength(3));
      for (final row in book.rows) {
        expect(row.original, hasLength(5));
        expect(row.traces, isEmpty);
        expect(row.expectedEdits, isEmpty);
      }
      book.rows[1].addTrace(action(EraseTestMode.raw));
      book.rows[1].addExpectedEdit(action(EraseTestMode.whole));
      expect(book.rows.first.expected, hasLength(5));
      expect(book.rows.last.expected, hasLength(5));
      expect(() => book.rows[1].run(), throwsStateError);
      expect(find.text('确认预期'), findsNothing);
      expect(find.text('中格：涂划'), findsNothing);
    },
  );

  testWidgets(
    'export cancellation and failure never report success; unsaved exit requires choice',
    (tester) async {
      final capture = GlobalKey();
      await tester.runAsync(() async {
        await (FontLoader('NotoSansSC')
              ..addFont(loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf')))
            .load();
      });
      final picker = _Picker();
      FilePicker.platform = picker;
      final store = MemoryKeyValueStore();
      final repo = await LibraryRepository.open(store: store);
      await tester.pumpWidget(
        RepaintBoundary(
          key: capture,
          child: MaterialApp(
            theme: buildNoteTheme(Brightness.dark),
            debugShowCheckedModeBanner: false,
            home: Builder(
              builder: (context) => TextButton(
                onPressed: () => showEraseDatasetDialog(context, repo),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await settleCollector(tester);
      await tester.tap(find.text('导出'));
      await settleCollector(tester);
      await tester.tap(find.text('取消'));
      await settleCollector(tester);
      expect(picker.captured, isNull);
      await tester.tap(find.text('导出'));
      await settleCollector(tester);
      await tester.tap(find.text('确定'));
      await settleCollector(tester);
      expect(picker.captured, isNull);
      await tester.tap(find.text('保存导出文件'));
      await settleCollector(tester);
      expect(picker.captured, isNotNull);
      expect(find.text('测试样本已导出。'), findsNothing);
      picker.fail = true;
      await tester.tap(find.text('保存导出文件'));
      await settleCollector(tester);
      expect(find.text('导出失败，请重试。'), findsOneWidget);
      store.failNextCommit = true;
      final cell = find.byKey(const ValueKey('cell-0-0'));
      await tester.dragFrom(
        tester.getTopLeft(cell) + const Offset(30, 30),
        const Offset(90, 0),
      );
      await settleCollector(tester);
      store.failNextCommit = true;
      await tester.tap(find.byType(IconButton).first);
      await settleCollector(tester);
      expect(find.text('还有未保存的样本'), findsOneWidget);
      await tester.runAsync(() async {
        final image =
            await (capture.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary)
                .toImage();
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        final file = File(
          'artifacts/reports/verification/list-panels/unsaved-erase-confirm-dark.png',
        );
        await file.parent.create(recursive: true);
        await file.writeAsBytes(data!.buffer.asUint8List());
        image.dispose();
      });
      await tester.tap(find.text('返回保存'));
      await settleCollector(tester);
      expect(find.byType(EraseDatasetScreen), findsOneWidget);
      store.failNextCommit = true;
      await tester.tap(find.byType(IconButton).first);
      await settleCollector(tester);
      await tester.tap(find.text('放弃并离开'));
      await settleCollector(tester);
      expect(find.text('open'), findsOneWidget);
      expect(await repo.readEraseTestBook(), isNull);
    },
  );
  testWidgets(
    'narrow viewport horizontal and vertical scrolling preserves cell-local trace coordinates',
    (tester) async {
      tester.view.physicalSize = const Size(390, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      await tester.pumpWidget(
        MaterialApp(home: EraseDatasetScreen(repository: repo)),
      );
      await settleCollector(tester);
      await tester.tap(find.text('添一行'));
      await settleCollector(tester);
      final vertical = tester
          .stateList<ScrollableState>(find.byType(Scrollable))
          .firstWhere((s) => s.position.axis == Axis.vertical);
      vertical.position.jumpTo(vertical.position.maxScrollExtent);
      await settleCollector(tester);
      final left = find.byKey(const ValueKey('cell-1-0'));
      await tester.dragFrom(
        tester.getTopLeft(left) + const Offset(30, 70),
        const Offset(200, 0),
      );
      await settleCollector(tester);
      final horizontal = tester
          .stateList<ScrollableState>(find.byType(Scrollable))
          .firstWhere((s) => s.position.axis == Axis.horizontal);
      horizontal.position.jumpTo(370);
      await settleCollector(tester);
      final middle = find.byKey(const ValueKey('cell-1-1'));
      await tester.dragFrom(
        tester.getTopLeft(middle) + const Offset(100, 20),
        const Offset(0, 160),
      );
      await settleCollector(tester);
      horizontal.position.jumpTo(horizontal.position.maxScrollExtent);
      await settleCollector(tester);
      final right = find.byKey(const ValueKey('cell-1-2'));
      await tester.dragFrom(
        tester.getTopLeft(right) + const Offset(100, 20),
        const Offset(0, 160),
      );
      await settleCollector(tester);
      final book = EraseTestBook.fromBytes((await repo.readEraseTestBook())!);
      expect(book.rows.last.traces.single.points.first.x, closeTo(100, .01));
      expect(book.rows.last.traces.single.points.first.y, closeTo(20, .01));
      expect(
        book.rows.last.expectedEdits.single.points.first.x,
        closeTo(100, .01),
      );
      expect(
        geometry(book.rows.last.expected),
        isNot(geometry(book.rows.last.original)),
      );
      expect(tester.takeException(), isNull);
    },
  );

  test('real file store serializes test saves with library writes and retains through all restores', () async {
    final directory = await Directory.systemTemp.createTemp(
      'erase-store-test-',
    );
    addTearDown(() => directory.delete(recursive: true));
    var repo = await LibraryRepository.open(
      store: await FileKeyValueStore.open(directory),
    );
    final book = EraseTestBook()..rows.single.addOriginal(line(70), brush);
    final bytes = Uint8List.fromList(book.bytes());
    await Future.wait([
      repo.saveEraseTestBook(bytes),
      repo.createNotebook('parallel note'),
      repo.saveSettings({'test': true}),
      repo.saveEraseTestBook(bytes),
    ]);
    final note = repo.notebooks.single;
    final native = await repo.exportNative(note.id);
    final backup = await repo.exportBackup();
    await repo.importNative(native);
    expect(await repo.readEraseTestBook(), bytes);
    await repo.restoreBackup(backup);
    expect(await repo.readEraseTestBook(), bytes);
    await repo.restoreBackup(backup, replace: true);
    expect(await repo.readEraseTestBook(), bytes);
    await repo.restorePreviousBackup();
    expect(await repo.readEraseTestBook(), bytes);
    await repo.close();
    repo = await LibraryRepository.open(
      store: await FileKeyValueStore.open(directory),
    );
    expect(await repo.readEraseTestBook(), bytes);
    expect(repo.notebooks, isNotEmpty);
    expect(repo.settings['test'], true);
    expect((await repo.checkIntegrity()).errors, isEmpty);
    await repo.close();
  });

  test(
    'local spill three-column replay persists independent expected geometry',
    () async {
      const localBrush = BrushPreset(
        kind: BrushKind.ballpoint,
        width: 2,
        pressureEnabled: false,
        speedEnabled: false,
        tiltEnabled: false,
      );
      final row = EraseTestRow()
        ..addOriginal(const [
          InkPoint(10, 50, time: 10),
          InkPoint(90, 50, time: 20),
        ], localBrush)
        ..addOriginal(const [
          InkPoint(86, 20, time: 30),
          InkPoint(86, 40, time: 40),
        ], localBrush);
      final original = jsonEncode(geometry(row.original));
      row.addTrace(
        EraseTestAction(
          mode: EraseTestMode.scribble,
          points: const [
            InkPoint(20, 20),
            InkPoint(80, 20),
            InkPoint(80, 80),
            InkPoint(20, 80),
            InkPoint(20, 20),
          ],
        ),
      );
      row.addExpectedEdit(
        EraseTestAction(
          mode: EraseTestMode.partial,
          radius: 20,
          points: const [InkPoint(50, 49), InkPoint(50, 51)],
        ),
      );
      final expected = jsonEncode(geometry(row.expected));
      row.run();
      bool painted(List<NoteObject> objects, Offset p) =>
          objects.any((o) => buildInkOutline(o).contains(pageToObject(o, p)));
      void verify(EraseTestRow r) {
        expect(jsonEncode(geometry(r.original)), original);
        expect(jsonEncode(geometry(r.expected)), expected);
        expect(painted(r.actual!, const Offset(50, 50)), isFalse);
        expect(painted(r.actual!, const Offset(12, 50)), isTrue);
        expect(painted(r.actual!, const Offset(88, 50)), isTrue);
        expect(painted(r.actual!, const Offset(86, 30)), isTrue);
        expect(r.actual!.length, 3);
      }

      verify(row);
      final actual = jsonEncode(geometry(row.actual!));
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final book = EraseTestBook(rows: [row]);
      await repo.saveEraseTestBook(book.bytes());
      final restored = EraseTestBook.fromBytes(
        (await repo.readEraseTestBook())!,
      );
      verify(restored.rows.single);
      restored.rows.single.run();
      verify(restored.rows.single);
      expect(jsonEncode(geometry(restored.rows.single.actual!)), actual);
      restored.rows.single.undoTrace();
      expect(restored.rows.single.actual, isNull);
      expect(jsonEncode(geometry(restored.rows.single.expected)), expected);
      await repo.close();
    },
  );

  test('columns share original until annotation, retain independent truth and replay', () {
    final row = EraseTestRow()..addOriginal(line(70), brush);
    expect(geometry(row.expected), geometry(row.original));
    row.addOriginal(line(130), brush);
    row.addTrace(action(EraseTestMode.whole));
    expect(row.original.length, 2);
    expect(row.expected.length, 2);
    expect(() => row.addOriginal(line(160), brush), throwsStateError);
    row.addExpectedEdit(action(EraseTestMode.partial));
    expect(row.original.length, 2);
    expect(row.expected.length, greaterThan(2));
    row.confirmed = true;
    row.run();
    expect(row.actual, isEmpty);
    final book = EraseTestBook(rows: [row]);
    final restored = EraseTestBook.fromBytes(book.bytes());
    expect(geometry(restored.rows.single.expected), geometry(row.expected));
    expect(restored.rows.single.confirmed, isTrue);
    restored.rows.single.run();
    expect(restored.rows.single.actual, isEmpty);
    final j = jsonDecode(utf8.decode(book.bytes())) as Map;
    expect(j['cellWidth'], 360);
    expect(j['rows'][0]['original'][0]['points'][0], contains(.3));
    expect(j['rows'][0]['deletionTraces'][0]['elapsedMicros'], 1234);
    expect(j['rows'][0]['expected']['source'], 'user_edited_third_cell');
    expect(j['rows'][0]['original'][0].containsKey('text'), isFalse);
    expect(j['rows'][0]['original'][0].containsKey('assetId'), isFalse);
  });
  test(
    'explicit lasso and undo do not infer intentions or overwrite original',
    () {
      final row = EraseTestRow()
        ..addOriginal(line(70), brush)
        ..addOriginal(line(160), brush);
      row.addExpectedEdit(
        EraseTestAction(
          mode: EraseTestMode.lasso,
          points: const [
            InkPoint(10, 40),
            InkPoint(260, 40),
            InkPoint(260, 100),
            InkPoint(10, 100),
          ],
        ),
      );
      expect(row.expected.length, 1);
      expect(row.confirmed, isFalse);
      row.undoExpected();
      expect(row.expected.length, 2);
      row.addOriginal(line(200), brush);
      expect(row.expected.length, 3);
      expect(row.originalLocked, isFalse);
      row.addTrace(action(EraseTestMode.partial));
      row.undoTrace();
      expect(row.originalLocked, isFalse);
    },
  );
  test('bounds and malformed dataset do not silently truncate', () {
    expect(
      () =>
          EraseTestBook(rows: List.generate(21, (_) => EraseTestRow())).bytes(),
      throwsFormatException,
    );
    final row = EraseTestRow()
      ..addOriginal(line(70), brush)
      ..addTrace(
        EraseTestAction(
          points: const [InkPoint(double.nan, 0)],
          mode: EraseTestMode.whole,
        ),
      );
    expect(() => EraseTestBook(rows: [row]).bytes(), throwsFormatException);
  });
  testWidgets(
    'local save reload, zoom coordinates, reset cancel and save retry',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = MemoryKeyValueStore();
      final repo = await LibraryRepository.open(store: store);
      await tester.pumpWidget(
        MaterialApp(home: EraseDatasetScreen(repository: repo)),
      );
      await settleCollector(tester);
      final cell = find.byKey(const ValueKey('cell-0-0'));
      await tester.dragFrom(
        tester.getTopLeft(cell) + const Offset(40, 70),
        const Offset(180, 0),
      );
      await settleCollector(tester);
      final saved = EraseTestBook.fromBytes(
        (await store.read(eraseTestStoreKey))!,
      );
      expect(saved.rows.single.original, hasLength(1));
      expect(saved.rows.single.expected, hasLength(1));
      expect(repo.notebooks, isEmpty);
      await tester.tap(find.text('重置此行'));
      await settleCollector(tester);
      await tester.tap(find.text('取消'));
      await settleCollector(tester);
      expect(
        EraseTestBook.fromBytes((await store.read(eraseTestStoreKey))!)
            .rows
            .single
            .original,
        hasLength(1),
      );
      store.failNextCommit = true;
      await tester.dragFrom(
        tester.getTopLeft(cell) + const Offset(40, 130),
        const Offset(180, 0),
      );
      await settleCollector(tester);
      expect(find.text('重试保存'), findsOneWidget);
      expect(
        EraseTestBook.fromBytes((await store.read(eraseTestStoreKey))!)
            .rows
            .single
            .original,
        hasLength(1),
      );
      await tester.tap(find.text('重试保存'));
      await settleCollector(tester);
      expect(find.byType(MaterialBanner), findsNothing);
      expect(find.text('测试本未保存，请重试或导出后再离开。'), findsNothing);
      expect(
        EraseTestBook.fromBytes((await store.read(eraseTestStoreKey))!)
            .rows
            .single
            .original,
        hasLength(2),
      );
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        MaterialApp(home: EraseDatasetScreen(repository: repo)),
      );
      await settleCollector(tester);
      expect(find.text('已保存'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('three cells stay independent and zoom keeps local coordinates', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = MemoryKeyValueStore();
    final repo = await LibraryRepository.open(store: store);
    await tester.pumpWidget(
      MaterialApp(home: EraseDatasetScreen(repository: repo)),
    );
    await settleCollector(tester);
    final zoomSlider = tester.widgetList<Slider>(find.byType(Slider)).last;
    zoomSlider.onChanged!(.5);
    await settleCollector(tester);
    final left = find.byKey(const ValueKey('cell-0-0'));
    await tester.dragFrom(
      tester.getTopLeft(left) + const Offset(20, 35),
      const Offset(90, 0),
    );
    await settleCollector(tester);
    var book = EraseTestBook.fromBytes((await store.read(eraseTestStoreKey))!);
    expect(book.rows.single.original.single.position.dx, closeTo(40, .01));
    expect(book.rows.single.original.single.position.dy, closeTo(70, .01));
    final middle = find.byKey(const ValueKey('cell-0-1'));
    await tester.dragFrom(
      tester.getTopLeft(middle) + const Offset(50, 10),
      const Offset(0, 80),
    );
    await settleCollector(tester);
    book = EraseTestBook.fromBytes((await store.read(eraseTestStoreKey))!);
    expect(book.rows.single.original.length, 1);
    expect(book.rows.single.traces.length, 1);
    expect(
      geometry(book.rows.single.expected),
      geometry(book.rows.single.original),
    );
    final right = find.byKey(const ValueKey('cell-0-2'));
    await tester.dragFrom(
      tester.getTopLeft(right) + const Offset(50, 10),
      const Offset(0, 80),
    );
    await settleCollector(tester);
    book = EraseTestBook.fromBytes((await store.read(eraseTestStoreKey))!);
    expect(book.rows.single.original.length, 1);
    expect(book.rows.single.expected.length, 2);
    expect(book.rows.single.confirmed, isFalse);
    expect(find.text('确认预期'), findsNothing);
    expect(book.rows.single.toJson(0)['expected']['status'], 'user_edited');
    expect(book.rows.single.traces.single.mode, EraseTestMode.raw);
    await tester.tap(find.text('重置此行'));
    await settleCollector(tester);
    await tester.tap(find.text('重置'));
    await tester.pumpAndSettle(); // Wait for confirmation to leave the overlay.
    await settleCollector(tester);
    book = EraseTestBook.fromBytes((await store.read(eraseTestStoreKey))!);
    expect(book.rows.single.original, isEmpty);
    expect(tester.takeException(), isNull);
  });
  testWidgets('invalid stored data is not replaced with an empty notebook', (
    tester,
  ) async {
    final store = MemoryKeyValueStore();
    await store.commit({
      eraseTestStoreKey: Uint8List.fromList(utf8.encode('bad')),
    });
    final repo = await LibraryRepository.open(store: store);
    await tester.pumpWidget(
      MaterialApp(home: EraseDatasetScreen(repository: repo)),
    );
    await settleCollector(tester);
    expect(find.text('测试本未能读取。原数据未覆盖，请重试。'), findsOneWidget);
    expect(utf8.decode((await store.read(eraseTestStoreKey))!), 'bad');
  });
  for (final brightness in Brightness.values) {
    for (final width in [390.0, 1200.0]) {
      testWidgets('table ${brightness.name} $width readable at large text', (
        tester,
      ) async {
        tester.view.physicalSize = Size(width, 1000);
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = 1.6;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await tester.runAsync(() async {
          await (FontLoader('NotoSansSC')..addFont(
                loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf'),
              ))
              .load();
          await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
                rootBundle.load(
                  'packages/lucide_icons_flutter/assets/lucide.ttf',
                ),
              ))
              .load();
        });
        final store = MemoryKeyValueStore();
        final row = EraseTestRow()
          ..addOriginal(line(70), brush)
          ..addOriginal(line(150), brush)
          ..addTrace(action(EraseTestMode.whole))
          ..addExpectedEdit(action(EraseTestMode.partial));
        await store.commit({
          eraseTestStoreKey: EraseTestBook(rows: [row]).bytes(),
        });
        final repo = await LibraryRepository.open(store: store);
        final key = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: key,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildNoteTheme(brightness),
              home: EraseDatasetScreen(repository: repo),
            ),
          ),
        );
        await settleCollector(tester);
        expect(tester.takeException(), isNull);
        await tester.runAsync(() async {
          final image =
              await (key.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage();
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          final file = File(
            'artifacts/reports/verification/donglan/erase-table-${brightness.name}-$width.png',
          );
          await file.parent.create(recursive: true);
          await file.writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
      });
    }
  }
}
