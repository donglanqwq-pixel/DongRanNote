import 'support/font_fixtures.dart';

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/note_dialog.dart';
import 'package:lightweight_notes/ui/note_menu.dart';
import 'package:lightweight_notes/ui/note_snapshots_dialog.dart';
import 'package:lightweight_notes/ui/note_painter.dart';

class _DelayedStore extends MemoryKeyValueStore {
  Completer<void>? commitGate;
  Completer<void>? previewGate;
  int gatedPreviewReads = 0;
  int readCount = 0;
  @override
  Future<Uint8List?> read(String key) async {
    readCount++;
    if (key == 'notebook/n' && previewGate != null) {
      gatedPreviewReads++;
      await previewGate!.future;
    }
    return super.read(key);
  }

  @override
  Future<void> commit(
    Map<String, Uint8List> writes, {
    Set<String> deletes = const {},
  }) async {
    await commitGate?.future;
    await super.commit(writes, deletes: deletes);
  }
}

Future<T> _drive<T>(WidgetTester tester, Future<T> operation) async {
  var done = false;
  operation.then<void>(
    (_) => done = true,
    onError: (Object _) {
      done = true;
    },
  );
  for (var i = 0; !done && i < 300; i++) {
    await tester.pump(const Duration(milliseconds: 10));
  }
  expect(done, isTrue, reason: 'cooperative storage operation completed');
  return operation;
}

class _Fixture {
  late LibraryRepository repo;
  late PageBlockStore store;
  final raw = _DelayedStore();
  DateTime clock = DateTime.utc(2026, 11, 15, 8, 30, 12);

  Future<void> open({int versions = 0}) async {
    store = await PageBlockStore.open(
      raw,
      snapshots: AutomaticSnapshotPolicy(
        interval: const Duration(minutes: 15),
        maxPerNotebook: 20,
      ),
      now: () => clock,
    );
    repo = await LibraryRepository.open(store: store);
    for (var i = 0; i < versions; i++) {
      await repo.saveNotebook(
        Notebook(
          id: 'n',
          title: '课堂笔记',
          pages: [
            NotePage(
              id: 'p',
              label: '版本 $i',
              objects: [
                NoteObject(
                  id: 'ink',
                  type: ObjectType.ink,
                  points: [
                    const InkPoint(70, 110),
                    InkPoint(350, 160 + i * 7.0),
                    const InkPoint(280, 280),
                    const InkPoint(90, 245),
                  ],
                ),
              ],
            ),
          ],
        ),
      );
      clock = clock.add(const Duration(minutes: 16));
    }
  }
}

Future<void> _mount(
  WidgetTester tester,
  LibraryRepository repo, {
  Brightness brightness = Brightness.light,
  double width = 390,
  double height = 900,
  double textScale = 1.6,
  bool settle = true,
  GlobalKey? captureKey,
}) async {
  tester.view.physicalSize = Size(width, height);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    RepaintBoundary(
      key: captureKey,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildNoteTheme(brightness),
        builder: (_, child) => MediaQuery(
          data: MediaQueryData(
            size: Size(width, height),
            padding: const EdgeInsets.fromLTRB(12, 32, 12, 24),
            textScaler: TextScaler.linear(textScale),
          ),
          child: child!,
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () => showAutomaticNoteSnapshots(context, repo, 'n'),
                child: const Text('打开快照'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
  }
}

Future<void> _capture(WidgetTester tester, GlobalKey key, String name) async {
  await tester.runAsync(() async {
    final image =
        await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary)
            .toImage();
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    final compressed = img.encodeJpg(
      img.Image.fromBytes(
        width: image.width,
        height: image.height,
        bytes: data!.buffer,
        numChannels: 4,
      ),
      quality: 80,
    );
    final output =
        Platform.environment['NOTE_SNAPSHOTS_CAPTURE'] ??
        'artifacts/reports/verification/note-snapshots-ui';
    final file = File('$output/$name.jpg');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(compressed);
    image.dispose();
  });
}

void _expectSafe(WidgetTester tester, double width) {
  final glass = find.descendant(
    of: find.byType(NoteDialog),
    matching: find.byType(NoteGlassSurface),
  );
  final rect = tester.getRect(glass);
  expect(rect.left, greaterThanOrEqualTo(28));
  expect(rect.right, lessThanOrEqualTo(width - 28));
  expect(rect.top, greaterThanOrEqualTo(32));
  expect(rect.bottom, lessThanOrEqualTo(876));
  expect(tester.takeException(), isNull);
}

Future<void> _snapshotAction(
  WidgetTester tester,
  String label, {
  bool settle = true,
}) async {
  final selected = find.byWidgetPredicate(
    (w) =>
        w is Semantics &&
        w.properties.selected == true &&
        w.key is ValueKey<String> &&
        (w.key! as ValueKey<String>).value.startsWith('note-snapshot-'),
  );
  final menu = selected.evaluate().isNotEmpty
      ? find.descendant(of: selected, matching: find.byTooltip('快照操作'))
      : find.byTooltip('快照操作').hitTestable();
  await tester.ensureVisible(menu);
  await tester.tap(menu);
  await tester.pumpAndSettle();
  await tester.tap(find.text(label));
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
    await tester.pump();
  }
}

NotePage _handwrittenPage(String id, String label, double offset) => NotePage(
  id: id,
  label: label,
  objects: [
    NoteObject(
      id: 'ink-$label',
      type: ObjectType.ink,
      points: [
        InkPoint(60, 90 + offset),
        InkPoint(240, 180 + offset),
        InkPoint(100, 300 + offset),
        InkPoint(360, 390 + offset),
      ],
    ),
  ],
);

Finder _paintedPage(String id) => find.byWidgetPredicate(
  (widget) =>
      widget is CustomPaint &&
      widget.painter is NotePainter &&
      (widget.painter! as NotePainter).page.id == id,
);

Semantics _pageTabSemantics(WidgetTester tester, String id) => tester
    .widgetList<Semantics>(
      find.ancestor(
        of: find.byKey(ValueKey('snapshot-page-$id')),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Semantics &&
              (widget.properties.label?.startsWith('第 ') ?? false),
        ),
      ),
    )
    .single;

void _expectUndoBesideDone(WidgetTester tester) {
  final undo = find.byKey(const ValueKey('snapshot-undo'));
  final done = find.byKey(const ValueKey('snapshot-select-pages'));
  expect(undo.hitTestable(), findsOneWidget);
  expect(find.descendant(of: undo, matching: find.byType(Text)), findsNothing);
  expect(
    find.descendant(of: undo, matching: find.byIcon(LucideIcons.undo2)),
    findsOneWidget,
  );
  expect(find.descendant(of: done, matching: find.text('完成')), findsOneWidget);
  expect(
    tester.getRect(undo).right,
    lessThanOrEqualTo(tester.getRect(done).left),
  );
  expect(tester.getCenter(undo).dy, closeTo(tester.getCenter(done).dy, 1));
}

Future<NotePainter> _readyPainter(
  WidgetTester tester,
  String id, {
  bool settle = true,
}) async {
  Iterable<NotePainter> painters() => tester
      .widgetList<CustomPaint>(find.byType(CustomPaint))
      .map((w) => w.painter)
      .whereType<NotePainter>()
      .where((p) => p.page.id == id);
  for (var frame = 0; frame < 200 && painters().isEmpty; frame++) {
    await tester.pump(const Duration(milliseconds: 10));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  expect(painters(), isNotEmpty, reason: 'requested page became paintable');
  if (settle) await tester.pumpAndSettle();
  return painters().first;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    for (final font in {
      'NotoSansSC': 'assets/fonts/NotoSansSC-Regular.ttf',
      'packages/lucide_icons_flutter/Lucide':
          'packages/lucide_icons_flutter/assets/lucide.ttf',
    }.entries) {
      await (FontLoader(font.key)..addFont(loadFontFixture(font.value))).load();
    }
  });

  for (final width in [390.0, 1180.0]) {
    for (final textScale in [1.0, 2.0]) {
      testWidgets(
        'snapshot picker keeps preview geometry through metadata load '
        '$width text=$textScale',
        (tester) async {
          final fixture = _Fixture();
          await _drive(tester, fixture.open(versions: 2));
          final versions = await fixture.repo.noteSnapshots('n');
          final capture = GlobalKey();
          await _mount(
            tester,
            fixture.repo,
            width: width,
            textScale: textScale,
            captureKey: capture,
          );
          final gate = Completer<void>();
          fixture.raw.previewGate = gate;
          addTearDown(() {
            if (!gate.isCompleted) gate.complete();
          });
          await tester.tap(find.text('打开快照'));
          for (
            var frame = 0;
            frame < 30 && find.byType(NoteDialog).evaluate().isEmpty;
            frame++
          ) {
            await tester.pump(const Duration(milliseconds: 16));
          }
          if (width < 760) {
            await tester.tap(
              find.byKey(ValueKey('note-snapshot-${versions.first.id}')),
            );
          }
          for (
            var frame = 0;
            frame < 25 && fixture.raw.gatedPreviewReads == 0;
            frame++
          ) {
            await tester.pump(const Duration(milliseconds: 16));
          }
          await tester.pump(const Duration(milliseconds: 240));
          expect(fixture.raw.gatedPreviewReads, greaterThan(0));
          final frame = find.byKey(const ValueKey('snapshot-preview-frame'));
          final before = tester.getRect(frame);
          final select = find.byKey(const ValueKey('snapshot-select-pages'));
          expect(tester.widget<TextButton>(select).onPressed, isNull);
          if (textScale == 1) {
            await _capture(tester, capture, 'picker-loading-$width');
          }
          fixture.raw.previewGate = null;
          gate.complete();
          // Inspect every loading/entrance frame, not just the settled result.
          for (var tick = 0; tick < 24; tick++) {
            await tester.pump(const Duration(milliseconds: 16));
            expect(tester.getRect(frame), before);
          }
          await tester.pumpAndSettle();
          expect(tester.getRect(frame), before);
          expect(tester.widget<TextButton>(select).onPressed, isNotNull);
          // Narrow layouts intentionally show only the preview. Return to the
          // list to choose the earlier version before checking its red page number.
          if (width < 760) {
            await tester.tap(find.byTooltip('返回版本列表'));
            await tester.pumpAndSettle();
            await tester.tap(
              find.byKey(ValueKey('note-snapshot-${versions.last.id}')),
            );
          } else {
            await tester.tap(
              find.byKey(ValueKey('note-snapshot-${versions.last.id}')),
            );
          }
          await tester.pumpAndSettle();
          expect(tester.getRect(frame), before);
          expect(find.text('有修改'), findsNothing);
          final number = tester.widget<TextButton>(
            find.byKey(const ValueKey('snapshot-page-p')),
          );
          expect(
            number.style!.foregroundColor!.resolve({}),
            noteDestructiveColorFor(
              tester.element(find.byKey(const ValueKey('snapshot-page-p'))),
            ),
          );
          expect(
            find.descendant(
              of: find.byKey(const ValueKey('snapshot-page-list')),
              matching: find.byIcon(LucideIcons.circle),
            ),
            findsNothing,
          );
          if (textScale == 1) {
            await _capture(tester, capture, 'picker-ready-red-$width');
          }
          _expectSafe(tester, width);
          await tester.pumpWidget(const SizedBox());
          await tester.pumpAndSettle();
          await fixture.repo.close();
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  for (final width in [390.0, 1180.0]) {
    testWidgets('snapshot row menu acts on its own historical version $width', (
      tester,
    ) async {
      final fixture = _Fixture();
      await _drive(tester, fixture.open(versions: 2));
      final oldest = (await fixture.repo.noteSnapshots('n')).last;
      final capture = GlobalKey();
      await _mount(
        tester,
        fixture.repo,
        width: width,
        textScale: width < 600 ? 1.6 : 1,
        captureKey: capture,
      );
      await tester.tap(find.text('打开快照'));
      await tester.pumpAndSettle();
      final menu = find.descendant(
        of: find.byKey(ValueKey('snapshot-menu-${oldest.id}')),
        matching: find.byTooltip('快照操作'),
      );
      await tester.tap(menu);
      await tester.pumpAndSettle();
      await _capture(tester, capture, 'card-menu-$width');
      await tester.tap(find.text('另存笔记'));
      await tester.pumpAndSettle();
      final copy = fixture.repo.notebooks.singleWhere((n) => n.id != 'n');
      expect(copy.pages.single.label, '版本 0');
      expect(fixture.repo.notebook('n')!.pages.single.label, '版本 1');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await fixture.repo.close();
    });
  }

  for (final scale in [1.0, 2.0]) {
    testWidgets('snapshot card uses two aligned rows at scale $scale', (
      tester,
    ) async {
      final fixture = _Fixture();
      await _drive(tester, fixture.open(versions: 1));
      final version = (await fixture.repo.noteSnapshots('n')).single;
      final capture = GlobalKey();
      await _mount(
        tester,
        fixture.repo,
        width: 1180,
        textScale: scale,
        captureKey: capture,
      );
      await tester.tap(find.text('打开快照'));
      await tester.pumpAndSettle();
      final row = find.byKey(ValueKey('note-snapshot-${version.id}'));
      final date = tester.getRect(
        find.byKey(ValueKey('snapshot-date-${version.id}')),
      );
      final time = tester.getRect(
        find.byKey(ValueKey('snapshot-time-${version.id}')),
      );
      final count = tester.getRect(
        find.byKey(ValueKey('snapshot-count-${version.id}')),
      );
      final history = tester.getRect(
        find.descendant(
          of: row,
          matching: find.byKey(const ValueKey('snapshot-history-icon')),
        ),
      );
      final menuIcon = tester.getRect(
        find.descendant(
          of: row,
          matching: find.byWidgetPredicate(
            (w) => w is Icon && w.icon == LucideIcons.ellipsis,
          ),
        ),
      );
      expect(date.left, closeTo(time.left, .01));
      expect(history.center.dx, closeTo(count.center.dx, .01));
      expect(date.center.dy, closeTo(history.center.dy, .01));
      expect(date.center.dy, closeTo(menuIcon.center.dy, .01));
      expect(time.center.dy, closeTo(count.center.dy, .01));
      expect(
        find.descendant(of: row, matching: find.byType(ListTile)),
        findsNothing,
      );
      expect(
        find.byKey(ValueKey('snapshot-time-${version.id}')),
        findsOneWidget,
      );
      expect(
        tester
            .widget<Text>(find.byKey(ValueKey('snapshot-time-${version.id}')))
            .data,
        matches(RegExp(r'^\d{2}:\d{2}$')),
      );
      if (scale == 1) expect(tester.getSize(row).height, 76);
      await _capture(tester, capture, 'two-row-card-$scale');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await fixture.repo.close();
    });
  }

  for (final width in [390.0, 1180.0]) {
    testWidgets(
      'compact page navigation separates snapshot actions at $width',
      (tester) async {
        final fixture = _Fixture();
        await _drive(tester, fixture.open(versions: 1));
        final original = fixture.repo.notebook('n')!;
        await _drive(
          tester,
          fixture.repo.saveNotebook(
            original.copyWith(
              pages: [
                original.pages.first,
                NotePage(id: 'b', label: '手动留白'),
                NotePage(id: 'c'),
                NotePage(id: 'auto-4', automaticBlank: true),
                NotePage(id: 'auto-5', automaticBlank: true),
              ],
            ),
          ),
        );
        final version = (await fixture.repo.noteSnapshots('n')).first;
        final key = GlobalKey();
        await _mount(
          tester,
          fixture.repo,
          width: width,
          textScale: 1,
          captureKey: key,
        );
        await tester.tap(find.text('打开快照'));
        await tester.pumpAndSettle();
        if (width < 760) {
          await tester.tap(find.byKey(ValueKey('note-snapshot-${version.id}')));
          await tester.pumpAndSettle();
        }
        expect(
          find.byKey(const ValueKey('snapshot-page-auto-4')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('snapshot-page-auto-5')),
          findsNothing,
        );
        expect(find.byType(Checkbox), findsNothing);
        expect(find.text('未修改'), findsNothing);
        expect(find.text('取回所选').hitTestable(), findsNothing);
        await _capture(tester, key, 'refined-navigation-$width');
        dynamic indicator() => tester
            .widgetList<CustomPaint>(find.byType(CustomPaint))
            .map((w) => w.painter)
            .where((p) => p.runtimeType.toString() == '_PageTabIndicator')
            .single;
        await tester.tap(find.byKey(const ValueKey('snapshot-page-b')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(indicator().index as double, inExclusiveRange(0, 1));
        await tester.pumpAndSettle();
        expect(indicator().index, 1);
        await tester.tap(find.byKey(const ValueKey('snapshot-select-pages')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(find.text('取回所选').hitTestable(), findsNothing);
        expect(
          tester
              .widget<TextButton>(find.byKey(const ValueKey('snapshot-page-b')))
              .onPressed,
          isNull,
        );
        await _capture(tester, key, 'refined-selection-entry-$width');
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('snapshot-page-b')));
        await tester.pumpAndSettle();
        expect(find.text('已选 1 页'), findsOneWidget);
        expect(find.text('取回所选').hitTestable(), findsOneWidget);
        expect(find.text('另存笔记'), findsNothing);
        expect(find.text('恢复至此'), findsNothing);
        await _capture(tester, key, 'refined-selected-$width');
        await tester.tap(find.byKey(const ValueKey('snapshot-select-pages')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(find.text('取回所选').hitTestable(), findsNothing);
        await tester.pumpAndSettle();
        expect(find.byType(Checkbox), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await fixture.repo.close();
      },
    );
  }

  for (final brightness in Brightness.values) {
    for (final width in [390.0, 1180.0]) {
      testWidgets('snapshots ${brightness.name} $width safe large text', (
        tester,
      ) async {
        await tester.runAsync(() async {
          await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
                rootBundle.load(
                  'packages/lucide_icons_flutter/assets/lucide.ttf',
                ),
              ))
              .load();
          await (FontLoader('NotoSansSC')..addFont(
                loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf'),
              ))
              .load();
        });
        final fixture = _Fixture();
        await _drive(tester, fixture.open(versions: 18));
        final key = GlobalKey();
        final prefix = '${brightness.name}-$width';
        await _mount(
          tester,
          fixture.repo,
          brightness: brightness,
          width: width,
          captureKey: key,
        );
        final snapshots = await fixture.repo.noteSnapshots('n');
        await tester.tap(find.text('打开快照'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        _expectSafe(tester, width);
        await _capture(tester, key, '$prefix-enter');
        await tester.pumpAndSettle();
        _expectSafe(tester, width);
        await _capture(tester, key, '$prefix-list');
        final oldest = snapshots.last;
        await tester.scrollUntilVisible(
          find.byKey(ValueKey('note-snapshot-${oldest.id}')),
          240,
          scrollable: find.descendant(
            of: find.byKey(const ValueKey('snapshot-version-list')),
            matching: find.byWidgetPredicate(
              (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await _capture(tester, key, '$prefix-scrolled');
        await tester.tap(find.byKey(ValueKey('note-snapshot-${oldest.id}')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 40));
        expect(find.text('恢复此快照？'), findsNothing);
        await _capture(tester, key, '$prefix-exit');
        await tester.pumpAndSettle();
        expect(find.byTooltip('快照操作').hitTestable(), findsWidgets);
        _expectSafe(tester, width);
        await _capture(tester, key, '$prefix-preview');
        expect(find.byType(InteractiveViewer), findsOneWidget);
        expect(find.text('恢复此快照？'), findsNothing);
        if (width < 760) {
          await tester.tap(find.byTooltip('返回版本列表'));
          await tester.pumpAndSettle();
        }
        await tester.tap(find.byTooltip('关闭快照'));
        await tester.pumpAndSettle();
        expect(fixture.repo.notebook('n')!.pages.single.label, '版本 17');
        expect(await fixture.repo.noteSnapshots('n'), hasLength(18));
        await tester.pumpWidget(const SizedBox());
        await fixture.repo.close();
      });
    }
  }

  testWidgets('empty, outside and back dismissal never modify history', (
    tester,
  ) async {
    final fixture = _Fixture();
    await fixture.open();
    final key = GlobalKey();
    await _mount(tester, fixture.repo, captureKey: key);
    await tester.tap(find.text('打开快照'));
    await tester.pumpAndSettle();
    expect(find.text('暂无自动快照'), findsOneWidget);
    await _capture(tester, key, 'empty');
    await tester.tapAt(const Offset(2, 100));
    await tester.pumpAndSettle();
    expect(find.byType(NoteDialog), findsNothing);
    await tester.tap(find.text('打开快照'));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(NoteDialog), findsNothing);
    expect(await fixture.repo.noteSnapshots('n'), isEmpty);
    await tester.pumpWidget(const SizedBox());
    await fixture.repo.close();
  });

  testWidgets('confirmed restore protects current and retains library flags', (
    tester,
  ) async {
    final fixture = _Fixture();
    await _drive(tester, fixture.open(versions: 1));
    final old = (await fixture.repo.noteSnapshots('n')).single;
    final folder = await fixture.repo.createFolder('课堂资料');
    await fixture.repo.saveNotebook(
      fixture.repo
          .notebook('n')!
          .copyWith(
            folderId: folder.id,
            favorite: true,
            pinned: true,
            pages: [NotePage(id: 'current', label: '当前内容')],
          ),
    );
    final epoch = fixture.repo.restoreEpoch;
    await _mount(tester, fixture.repo);
    await tester.tap(find.text('打开快照'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('note-snapshot-${old.id}')));
    await tester.pumpAndSettle();
    await _snapshotAction(tester, '恢复至此');
    await tester.pumpAndSettle();
    final restored = fixture.repo.notebook('n')!;
    expect(restored.pages.single.label, '版本 0');
    expect(restored.folderId, folder.id);
    expect(restored.favorite, isTrue);
    expect(restored.pinned, isTrue);
    expect(fixture.repo.restoreEpoch, greaterThan(epoch));
    final history = await fixture.repo.noteSnapshots('n');
    expect(
      (await fixture.store.readNoteSnapshot(
        'n',
        history.first.id,
      )).notebook.pages.single.label,
      '当前内容',
    );
    expect(find.byType(NoteDialog), findsOneWidget);
    expect(find.text('已恢复到此版本'), findsOneWidget);
    _expectUndoBesideDone(tester);
    await tester.tap(find.byKey(const ValueKey('snapshot-undo')));
    await tester.pumpAndSettle();
    expect(fixture.repo.notebook('n')!.pages.single.label, '当前内容');
    expect(find.text('已撤回本次恢复'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await fixture.repo.close();
  });

  testWidgets('failed restore reports error without changing current note', (
    tester,
  ) async {
    final fixture = _Fixture();
    await _drive(tester, fixture.open(versions: 2));
    final oldest = (await fixture.repo.noteSnapshots('n')).last;
    await _mount(tester, fixture.repo);
    await tester.tap(find.text('打开快照'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('note-snapshot-${oldest.id}')));
    await tester.pumpAndSettle();
    fixture.raw.failNextCommit = true;
    await _snapshotAction(tester, '恢复至此');
    await tester.pumpAndSettle();
    expect(fixture.repo.notebook('n')!.pages.single.label, '版本 1');
    expect(find.textContaining('操作未完成：'), findsOneWidget);
    expect(find.text('已恢复'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await fixture.repo.close();
  });

  testWidgets('loading cannot open a dialog after navigation or disposal', (
    tester,
  ) async {
    final fixture = _Fixture();
    await _drive(tester, fixture.open(versions: 1));
    await _mount(tester, fixture.repo);
    var context = tester.element(find.text('打开快照'));
    final pending = showAutomaticNoteSnapshots(context, fixture.repo, 'n');
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('其他页面')),
      ),
    );
    await tester.pumpAndSettle();
    await pending;
    expect(find.text('其他页面'), findsOneWidget);
    expect(find.byType(NoteDialog), findsNothing);
    Navigator.of(tester.element(find.text('其他页面'))).pop();
    await tester.pumpAndSettle();
    context = tester.element(find.text('打开快照'));
    final gate = Completer<void>();
    fixture.raw.commitGate = gate;
    final saving = fixture.repo.saveSettings({'test': true});
    final disposed = showAutomaticNoteSnapshots(context, fixture.repo, 'n');
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    gate.complete();
    await saving;
    await disposed;
    expect(find.byType(NoteDialog), findsNothing);
    expect(tester.takeException(), isNull);
    await fixture.repo.close();
  });

  testWidgets('copy, select pages and undo remain in the preview workspace', (
    tester,
  ) async {
    final fixture = _Fixture();
    await fixture.open();
    await _drive(
      tester,
      fixture.repo.saveNotebook(
        Notebook(
          id: 'n',
          title: '课堂笔记',
          pages: [
            for (final id in ['a', 'b', 'c']) NotePage(id: id, label: '历史 $id'),
          ],
        ),
      ),
    );
    final version = (await fixture.repo.noteSnapshots('n')).single;
    await _drive(
      tester,
      fixture.repo.saveNotebook(
        Notebook(
          id: 'n',
          title: '课堂笔记',
          pages: [
            NotePage(id: 'a', label: '当前 a'),
            NotePage(id: 'd', label: '当前新增'),
            NotePage(id: 'tail', automaticBlank: true),
          ],
        ),
      ),
    );
    final key = GlobalKey();
    await _mount(
      tester,
      fixture.repo,
      width: 1180,
      textScale: 1,
      captureKey: key,
    );
    await tester.tap(find.text('打开快照'));
    await tester.pumpAndSettle();
    expect(find.text('当前新增 1 页'), findsNothing);
    final paper = find.byWidgetPredicate(
      (w) => w is CustomPaint && w.painter is NotePainter,
    );
    final paperBefore = tester.getRect(paper.first);
    await _snapshotAction(tester, '另存笔记');
    await tester.pumpAndSettle();
    expect(fixture.repo.catalogEntries, hasLength(2));
    expect(fixture.repo.notebook('n')!.pages.map((page) => page.id), [
      'a',
      'd',
      'tail',
    ]);
    expect(find.text('已另存为 课堂笔记（快照副本）'), findsOneWidget);
    expect(find.byKey(const ValueKey('note-notice-surface')), findsOneWidget);
    expect(
      tester.getRect(paper.first),
      paperBefore,
      reason: 'notice overlays preview without changing its layout',
    );
    await _capture(tester, key, 'copy-notice');
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(find.textContaining('已另存为'), findsNothing);
    expect(tester.getRect(paper.first), paperBefore);
    expect(find.byType(Checkbox), findsNothing);
    expect(find.text('未修改'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('snapshot-select-pages')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('snapshot-page-c')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('snapshot-page-b')));
    await tester.pumpAndSettle();
    await _capture(tester, key, 'selected-pages');
    await tester.tap(find.byKey(const ValueKey('snapshot-recover-pages')));
    await tester.pumpAndSettle();
    final restored = fixture.repo.notebook('n')!;
    expect(restored.pages.map((page) => page.label), [
      '当前 a',
      '历史 b',
      '历史 c',
      '当前新增',
      '',
    ]);
    expect(restored.pages.map((page) => page.id).toSet(), hasLength(5));
    expect(find.text('已取回所选页面'), findsOneWidget);
    _expectUndoBesideDone(tester);
    await _capture(tester, key, 'recovered-pages');
    await tester.tap(find.byKey(const ValueKey('snapshot-undo')));
    await tester.pumpAndSettle();
    expect(fixture.repo.notebook('n')!.pages.map((page) => page.id), [
      'a',
      'd',
      'tail',
    ]);
    expect(
      (await fixture.repo.noteSnapshots('n')).any((s) => s.id == version.id),
      isTrue,
    );
    await tester.pumpWidget(const SizedBox());
    await fixture.repo.close();
  });

  for (final brightness in Brightness.values) {
    for (final width in [390.0, 1180.0]) {
      testWidgets('continuous history recovers the changed original page before dismissal '
          '${brightness.name} $width', (tester) async {
        final fixture = _Fixture();
        await _drive(tester, fixture.open(versions: 2));
        final historical = Notebook(
          id: 'n',
          title: '多页课堂笔记',
          pages: [
            _handwrittenPage('a', '历史 a', 0),
            _handwrittenPage('b', '历史 b', 100),
            _handwrittenPage('c', '历史 c', 200),
          ],
        );
        await _drive(tester, fixture.repo.saveNotebook(historical));
        final versions = (await fixture.repo.noteSnapshots('n')).toList()
          ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
        expect(versions, hasLength(3));
        final current = historical.copyWith(
          pages: [
            _handwrittenPage('a', '当前 a', 30),
            _handwrittenPage('b', '当前 b', 160),
            _handwrittenPage('c', '当前 c', 260),
            _handwrittenPage('d', '当前新增', 310),
            NotePage(id: 'tail', automaticBlank: true),
          ],
        );
        await _drive(tester, fixture.repo.saveNotebook(current));
        final unchanged = {
          for (final page in fixture.repo.notebook('n')!.pages)
            if (page.id != 'b') page.id: page.toJson(),
        };
        final capture = GlobalKey();
        final prefix = 'continuous-${brightness.name}-$width';
        await _mount(
          tester,
          fixture.repo,
          width: width,
          brightness: brightness,
          textScale: width < 760 ? 1.8 : 1,
          captureKey: capture,
        );
        await tester.tap(find.text('打开快照'));
        await tester.pumpAndSettle();
        for (var index = 1; index < versions.length; index++) {
          expect(
            tester
                .getTopLeft(
                  find.byKey(
                    ValueKey('note-snapshot-${versions[index - 1].id}'),
                  ),
                )
                .dy,
            lessThan(
              tester
                  .getTopLeft(
                    find.byKey(ValueKey('note-snapshot-${versions[index].id}')),
                  )
                  .dy,
            ),
            reason: 'newer historical versions appear above older versions',
          );
        }
        await _capture(tester, capture, '$prefix-descending-list');
        if (width < 760) {
          await tester.tap(
            find.byKey(ValueKey('note-snapshot-${versions.first.id}')),
          );
          await tester.pumpAndSettle();
        }
        final first = await _readyPainter(tester, 'a');
        expect(first.page.label, '历史 a');
        expect(first.page.objects.single.points.first.y, 90);
        expect(find.byType(InteractiveViewer), findsOneWidget);
        expect(_pageTabSemantics(tester, 'a').properties.selected, isTrue);

        final viewer = find.byType(InteractiveViewer);
        final viewport = tester.getRect(viewer);
        final firstPaper = tester.getRect(_paintedPage('a'));
        final gesture = await tester.startGesture(viewport.center);
        // Keep the pointer down across the boundary: page feedback must follow
        // the live pan, without waiting for release or selecting a checkbox.
        await gesture.moveBy(
          Offset(0, -(firstPaper.bottom - viewport.center.dy - 40)),
        );
        await tester.pumpAndSettle();
        await _readyPainter(tester, 'b');
        for (final id in ['a', 'b']) {
          final visible = tester.getRect(_paintedPage(id)).intersect(viewport);
          expect(visible.height, greaterThan(20));
          expect(visible.width, greaterThan(20));
        }
        await _capture(tester, capture, '$prefix-half-page-pan');
        await gesture.moveBy(const Offset(0, -120));
        await tester.pumpAndSettle();
        expect(_pageTabSemantics(tester, 'b').properties.selected, isTrue);
        expect(_pageTabSemantics(tester, 'a').properties.selected, isFalse);
        for (final id in ['a', 'b', 'c']) {
          expect(_pageTabSemantics(tester, id).properties.checked, isNull);
        }
        expect(find.byType(Checkbox), findsNothing);
        await gesture.up();
        await tester.pumpAndSettle();

        Future<void> tapPageTab(String id) async {
          final tab = find.byKey(ValueKey('snapshot-page-$id'));
          final strip = find.byKey(const ValueKey('snapshot-page-list'));
          for (
            var attempt = 0;
            attempt < 8 && tab.hitTestable().evaluate().isEmpty;
            attempt++
          ) {
            final stripRect = tester.getRect(strip);
            final direction = tab.evaluate().isEmpty
                ? (id == 'b' ? 1.0 : -1.0)
                : tester.getCenter(tab).dx < stripRect.center.dx
                ? 1.0
                : -1.0;
            await tester.drag(
              strip,
              Offset(direction * stripRect.width * .6, 0),
            );
            await tester.pumpAndSettle();
          }
          expect(
            tab.hitTestable(),
            findsOneWidget,
            reason: 'page $id is reachable through the horizontal page strip',
          );
          await tester.tap(tab);
          await tester.pumpAndSettle();
        }

        await tapPageTab('c');
        await _readyPainter(tester, 'c');
        expect(_pageTabSemantics(tester, 'c').properties.selected, isTrue);
        expect(
          tester.getRect(_paintedPage('c')).intersect(viewport).height,
          greaterThan(viewport.height * .5),
          reason: 'page-number activation moves the actual historical paper',
        );
        await _capture(tester, capture, '$prefix-page-three');

        await tester.tap(find.byKey(const ValueKey('snapshot-select-pages')));
        await tester.pumpAndSettle();
        await tapPageTab('b');
        expect(_pageTabSemantics(tester, 'b').properties.checked, isTrue);
        expect(_pageTabSemantics(tester, 'a').properties.checked, isFalse);
        expect(_pageTabSemantics(tester, 'c').properties.checked, isFalse);
        expect(find.text('已选 1 页'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('snapshot-recover-pages')));
        await tester.pumpAndSettle();
        _expectUndoBesideDone(tester);
        final recovered = fixture.repo.notebook('n')!;
        expect(recovered.pages.map((page) => page.id), [
          'a',
          'b',
          'c',
          'd',
          'tail',
        ]);
        final recoveredB = recovered.pages.singleWhere(
          (page) => page.id == 'b',
        );
        expect(recoveredB.label, '历史 b');
        expect(
          recoveredB.objects.single.points.map((point) => point.toJson()),
          historical.pages[1].objects.single.points.map(
            (point) => point.toJson(),
          ),
        );
        await _capture(tester, capture, '$prefix-recovered-before-done');

        // Dismissing the modal without pressing 完成 must retain the committed
        // page replacement, including after the repository is closed/reopened.
        await tester.tapAt(const Offset(2, 100));
        await tester.pumpAndSettle();
        expect(find.byType(NoteDialog), findsNothing);
        await tester.pumpWidget(const SizedBox());
        await _drive(tester, fixture.repo.close());
        await _drive(tester, fixture.open());
        final reopened = await _drive(tester, fixture.repo.loadNotebook('n'));
        expect(reopened.pages.map((page) => page.id), [
          'a',
          'b',
          'c',
          'd',
          'tail',
        ]);
        final reopenedB = reopened.pages.singleWhere((page) => page.id == 'b');
        expect(reopenedB.label, '历史 b');
        expect(
          reopenedB.objects.single.points.map((point) => point.toJson()),
          historical.pages[1].objects.single.points.map(
            (point) => point.toJson(),
          ),
        );
        for (final page in reopened.pages.where((page) => page.id != 'b')) {
          expect(page.toJson(), unchanged[page.id]);
        }
        expect(tester.takeException(), isNull);
        await _drive(tester, fixture.repo.close());
      });
    }
  }

  testWidgets('restore in flight cannot close or run twice', (tester) async {
    final fixture = _Fixture();
    await _drive(tester, fixture.open(versions: 2));
    await _mount(tester, fixture.repo, width: 1180, textScale: 1);
    await tester.tap(find.text('打开快照'));
    await tester.pumpAndSettle();
    final gate = Completer<void>();
    fixture.raw.commitGate = gate;
    await _snapshotAction(tester, '恢复至此', settle: false);
    await tester.pump(const Duration(milliseconds: 80));
    expect(
      find.byKey(const ValueKey('card-menu-live-source')),
      findsOneWidget,
      reason: 'busy state is already active while the menu is still exiting',
    );
    final menus = tester.widgetList<NoteMenuButton<String>>(
      find.byType(NoteMenuButton<String>),
    );
    expect(menus, isNotEmpty);
    expect(
      menus.every(
        (menu) => menu
            .itemBuilder(tester.element(find.byType(NoteDialog)))
            .whereType<PopupMenuItem<String>>()
            .every((item) => !item.enabled),
      ),
      isTrue,
    );
    expect(
      tester
          .widget<IconButton>(
            find.byWidgetPredicate(
              (widget) => widget is IconButton && widget.tooltip == '关闭快照',
            ),
          )
          .onPressed,
      isNull,
    );
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.byType(NoteDialog), findsOneWidget);
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('已恢复到此版本'), findsOneWidget);
    _expectUndoBesideDone(tester);
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(find.byType(NoteDialog), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await fixture.repo.close();
  });

  testWidgets(
    'compact preview can return and reopen without using disposed media',
    (tester) async {
      final fixture = _Fixture();
      await _drive(tester, fixture.open(versions: 1));
      await _mount(tester, fixture.repo, width: 390, textScale: 1);
      final version = (await fixture.repo.noteSnapshots('n')).single;
      await tester.tap(find.text('打开快照'));
      await tester.pumpAndSettle();
      for (var i = 0; i < 2; i++) {
        await tester.tap(find.byKey(ValueKey('note-snapshot-${version.id}')));
        await tester.pumpAndSettle();
        expect(find.byType(InteractiveViewer), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('snapshot-version-list')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      }
      await tester.tap(find.byTooltip('关闭快照'));
      await tester.pumpAndSettle();
      expect(find.byType(NoteDialog), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await fixture.repo.close();
    },
  );

  testWidgets('short screen with large text keeps actions reachable', (
    tester,
  ) async {
    final fixture = _Fixture();
    await _drive(tester, fixture.open(versions: 1));
    await _mount(tester, fixture.repo, width: 740, height: 430, textScale: 2);
    final version = (await fixture.repo.noteSnapshots('n')).single;
    await tester.tap(find.text('打开快照'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(ValueKey('note-snapshot-${version.id}')),
      100,
      scrollable: find.descendant(
        of: find.byKey(const ValueKey('snapshot-version-list')),
        matching: find.byWidgetPredicate(
          (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
        ),
      ),
    );
    await tester.tap(find.byKey(ValueKey('note-snapshot-${version.id}')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final viewer = find.byType(InteractiveViewer);
    expect(viewer.hitTestable(), findsOneWidget);
    expect(tester.getSize(viewer).height, greaterThan(50));
    await _snapshotAction(tester, '另存笔记');
    expect(find.textContaining('已另存为'), findsOneWidget);
    expect(viewer.hitTestable(), findsOneWidget);
    expect(tester.getSize(viewer).height, greaterThan(50));
    await tester.pumpWidget(const SizedBox());
    await fixture.repo.close();
  });

  testWidgets('resizing snapshot preview keeps its historical image alive', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
            rootBundle.load('packages/lucide_icons_flutter/assets/lucide.ttf'),
          ))
          .load();
      await (FontLoader('NotoSansSC')
            ..addFont(loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf')))
          .load();
    });
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final fixture = _Fixture();
    await fixture.open();
    final pixels = img.Image(width: 40, height: 60);
    img.fill(pixels, color: img.ColorRgb8(200, 120, 60));
    final asset = await _drive(
      tester,
      fixture.repo.putAsset(
        Uint8List.fromList(img.encodePng(pixels)),
        filename: 'snapshot.png',
        mimeType: 'image/png',
      ),
    );
    await _drive(
      tester,
      fixture.repo.saveNotebook(
        Notebook(
          id: 'n',
          title: '历史图片',
          pages: [
            NotePage(
              id: 'p',
              objects: [
                NoteObject(
                  id: 'image',
                  type: ObjectType.image,
                  assetId: asset.id,
                  width: 240,
                  height: 360,
                ),
              ],
            ),
          ],
        ),
      ),
    );
    final key = GlobalKey();
    await _mount(
      tester,
      fixture.repo,
      width: 1180,
      textScale: 1,
      captureKey: key,
    );
    await tester.tap(find.text('打开快照'));
    for (
      var frame = 0;
      frame < 100 &&
          !tester
              .widgetList<CustomPaint>(find.byType(CustomPaint))
              .any((widget) => widget.painter is NotePainter);
      frame++
    ) {
      await tester.pump(const Duration(milliseconds: 10));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    await tester.pumpAndSettle();
    NotePainter painter() => tester
        .widgetList<CustomPaint>(find.byType(CustomPaint))
        .map((widget) => widget.painter)
        .whereType<NotePainter>()
        .single;
    expect(painter().media.cachedImageCount, 1);
    for (final width in [390.0, 1180.0, 390.0]) {
      await _mount(
        tester,
        fixture.repo,
        width: width,
        textScale: 1,
        captureKey: key,
      );
      expect(find.byType(NoteDialog), findsOneWidget);
      expect(find.byType(InteractiveViewer), findsOneWidget);
      expect(
        painter().media.cachedImageCount,
        1,
        reason: 'outgoing layout must not dispose the incoming preview media',
      );
      expect(tester.takeException(), isNull);
    }
    for (final width in [1180.0, 390.0, 1180.0, 390.0]) {
      await _mount(
        tester,
        fixture.repo,
        width: width,
        textScale: 1,
        captureKey: key,
        settle: false,
      );
      await tester.pump(const Duration(milliseconds: 40));
      expect(tester.takeException(), isNull);
    }
    await _capture(tester, key, 'resize-image-transition-40ms');
    await tester.pumpAndSettle();
    expect(painter().media.cachedImageCount, 1);
    expect(tester.takeException(), isNull);
    final media = painter().media;
    await tester.pumpWidget(const SizedBox());
    expect(
      media.cachedImageCount,
      0,
      reason: 'the final view releases decoded history images',
    );
    await fixture.repo.close();
  });
  Future<_Fixture> imagePages(
    WidgetTester tester, {
    int count = 2,
    int imageWidth = 40,
    int imageHeight = 60,
  }) async {
    final fixture = _Fixture();
    await fixture.open();
    final image = img.Image(width: imageWidth, height: imageHeight);
    img.fill(image, color: img.ColorRgb8(200, 120, 60));
    final asset = await _drive(
      tester,
      fixture.repo.putAsset(
        Uint8List.fromList(img.encodePng(image)),
        filename: 'cache.png',
        mimeType: 'image/png',
      ),
    );
    await _drive(
      tester,
      fixture.repo.saveNotebook(
        Notebook(
          id: 'n',
          title: '缓存预览',
          pages: [
            for (var p = 0; p < count; p++)
              NotePage(
                id: 'cache-$p',
                objects: [
                  NoteObject(
                    id: 'image-$p',
                    type: ObjectType.image,
                    assetId: asset.id,
                    width: 240,
                    height: 360,
                  ),
                  for (var i = 0; i < 96; i++)
                    NoteObject(
                      id: 'ink-$p-$i',
                      type: ObjectType.ink,
                      points: [
                        for (var j = 0; j < 8; j++)
                          InkPoint(20 + j * 10.0, 400 + i * 2.0 + j % 2),
                      ],
                    ),
                ],
              ),
          ],
        ),
      ),
    );
    return fixture;
  }

  testWidgets(
    'revisiting a ready page reuses media and recorded ink with zero storage reads',
    (tester) async {
      final fixture = await imagePages(tester);
      final capture = GlobalKey();
      await _mount(
        tester,
        fixture.repo,
        width: 1180,
        textScale: 1,
        captureKey: capture,
      );
      await tester.tap(find.text('打开快照'));
      final first = await _readyPainter(tester, 'cache-0');
      final ink = first.inkCache!;
      final recorded = ink.batches.recordings;
      expect(recorded, greaterThan(0));
      expect(first.media.cachedImageCount, 1);
      await tester.tap(find.byKey(const ValueKey('snapshot-page-cache-1')));
      final second = await _readyPainter(tester, 'cache-1');
      expect(
        first.media.cachedImageCount,
        1,
        reason: 'retained raster survives the outgoing view',
      );
      expect(ink.batches.entryCount, greaterThan(0));
      fixture.raw.readCount = 0;
      await tester.tap(find.byKey(const ValueKey('snapshot-page-cache-0')));
      final again = await _readyPainter(tester, 'cache-0');
      expect(identical(again.media, first.media), isTrue);
      expect(identical(again.inkCache, ink), isTrue);
      expect(ink.batches.recordings, recorded);
      expect(fixture.raw.readCount, 0);
      await _capture(tester, capture, 'ready-cache-warm');
      await tester.pumpWidget(const SizedBox());
      expect(first.media.cachedImageCount, 0);
      expect(second.media.cachedImageCount, 0);
      expect(ink.batches.entryCount, 0);
      await fixture.repo.close();
    },
  );

  testWidgets(
    'prepared raster cache shares its pixel budget and releases evicted exit views last',
    (tester) async {
      final fixture = await imagePages(
        tester,
        count: 3,
        imageWidth: 1800,
        imageHeight: 1200,
      );
      final capture = GlobalKey();
      await _mount(
        tester,
        fixture.repo,
        width: 1180,
        textScale: 1,
        captureKey: capture,
      );
      await tester.tap(find.text('打开快照'));
      final first = await _readyPainter(tester, 'cache-0');
      expect(first.media.cachedPixelBytes, greaterThan(8 * 1024 * 1024));
      await tester.tap(find.byKey(const ValueKey('snapshot-page-cache-1')));
      final second = await _readyPainter(tester, 'cache-1', settle: false);
      await tester.pump(const Duration(milliseconds: 40));
      expect(
        first.media.cachedImageCount,
        1,
        reason: 'eviction cannot dispose a still-painted exit image',
      );
      await _capture(tester, capture, 'ready-cache-eviction-40ms');
      await tester.pumpAndSettle();
      expect(first.media.cachedImageCount, 0);
      expect(first.inkCache!.batches.entryCount, 0);
      expect(
        second.media.cachedPixelBytes,
        lessThanOrEqualTo(16 * 1024 * 1024),
      );
      await tester.tap(find.byKey(const ValueKey('snapshot-page-cache-2')));
      final third = await _readyPainter(tester, 'cache-2');
      expect(second.media.cachedImageCount, 0);
      fixture.raw.readCount = 0;
      await tester.tap(find.byKey(const ValueKey('snapshot-page-cache-0')));
      final reloaded = await _readyPainter(tester, 'cache-0');
      expect(identical(first.media, reloaded.media), isFalse);
      expect(fixture.raw.readCount, greaterThan(0));
      expect(third.media.cachedImageCount, 0);
      await tester.pumpWidget(const SizedBox());
      expect(reloaded.media.cachedImageCount, 0);
      await fixture.repo.close();
    },
  );

  testWidgets('ready page LRU retains at most four entries', (tester) async {
    final fixture = await imagePages(tester, count: 6);
    await _mount(tester, fixture.repo, width: 1180, textScale: 1);
    await tester.tap(find.text('打开快照'));
    final first = await _readyPainter(tester, 'cache-0');
    final seen = [first];
    for (var p = 1; p < 6; p++) {
      await tester.tap(find.byKey(ValueKey('snapshot-page-cache-$p')));
      seen.add(await _readyPainter(tester, 'cache-$p'));
      expect(
        seen.where((painter) => painter.media.cachedImageCount > 0).length,
        lessThanOrEqualTo(4),
      );
    }
    expect(first.media.cachedImageCount, 0);
    await tester.pumpWidget(const SizedBox());
    expect(
      seen.every((painter) => painter.media.cachedImageCount == 0),
      isTrue,
    );
    await fixture.repo.close();
  });
}
