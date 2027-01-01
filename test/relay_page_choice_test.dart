import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/library_screen.dart';
import 'package:lightweight_notes/ui/note_dialog.dart';

import 'support/font_fixtures.dart';
import 'support/test_frame.dart';
import 'support/test_view.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(
    () => loadTestFonts([
      FixtureFont.sans,
      FixtureFont.genericSans,
      FixtureFont.lucide,
    ]),
  );

  NotePage page(String id, {bool blank = false}) => NotePage(
    id: id,
    width: 300,
    height: 400,
    objects: blank
        ? []
        : [
            NoteObject(
              id: '$id-text',
              type: ObjectType.text,
              text: id,
              position: const Offset(20, 20),
              width: 200,
              height: 60,
            ),
          ],
  );

  Future<LibraryRepository> repository() async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    await repo.saveNotebook(
      Notebook(
        id: 'relay-note',
        title: '本地课堂',
        pages: [page('blank', blank: true), page('first'), page('second')],
      ),
    );
    addTearDown(repo.dispose);
    return repo;
  }

  Future<void> mount(
    WidgetTester tester,
    LibraryRepository repo,
    Completer<void> ended,
    Future<void> Function(NotePage) send, {
    GlobalKey? capture,
    GlobalKey<NavigatorState>? navigator,
    bool narrow = false,
  }) async {
    tester.useView(
      narrow ? const Size(360, 720) : const Size(1100, 850),
      textScale: narrow ? 1.8 : 1,
    );
    await tester.pumpWidget(
      RepaintBoundary(
        key: capture,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildNoteTheme(Brightness.light, seed: defaultThemeSeed),
          navigatorKey: navigator,
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                child: const Text('开始选页'),
                onPressed: () => Navigator.of(context).push<void>(
                  MaterialPageRoute<void>(
                    builder: (_) => LibraryScreen.forImageRelay(
                      repository: repo,
                      onSendPage: send,
                      ended: ended.future,
                      cancel: () => ended.complete(),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('开始选页'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('新建笔记'), findsNothing);
    expect(find.byTooltip('导入'), findsNothing);
    expect(find.byKey(const ValueKey('library-select')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('note-card-relay-note')));
    await tester.pumpAndSettle();
  }

  Future<void> choose(WidgetTester tester, String id) async {
    final tile = find.byKey(ValueKey('relay-page-$id'));
    await tester.scrollUntilVisible(
      tile,
      120,
      scrollable: find.descendant(
        of: find.byKey(const ValueKey('relay-page-list')),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(tile);
    await tester.pump();
  }

  testWidgets(
    'only the selected committed page is returned without library edits',
    (tester) async {
      final repo = await repository();
      final entry = repo.catalogEntry('relay-note');
      final revision = repo.committedCatalogRevision;
      final recent = Map.of(repo.recent);
      final delivered = <NotePage>[];
      await mount(tester, repo, Completer<void>(), (page) async {
        delivered.add(page);
      });
      expect(find.text('第 1 页'), findsNothing);
      expect(
        tester
            .widget<FilledButton>(find.byKey(const ValueKey('relay-send-page')))
            .onPressed,
        isNull,
      );
      await choose(tester, 'second');
      await tester.tap(find.byKey(const ValueKey('relay-send-page')));
      await tester.pumpAndSettle();
      expect(delivered.map((page) => page.id), ['second']);
      expect(find.byType(NoteDialog), findsNothing);
      expect(find.byType(LibraryScreen), findsOneWidget);
      expect(identical(entry, repo.catalogEntry('relay-note')), isTrue);
      expect(repo.committedCatalogRevision, revision);
      expect(repo.recent, recent);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('cancel returns to local catalog and sends nothing', (
    tester,
  ) async {
    final repo = await repository();
    var sent = 0;
    await mount(tester, repo, Completer<void>(), (_) async {
      sent++;
    });
    await tester.tap(find.widgetWithText(TextButton, '取消选页'));
    await tester.pumpAndSettle();
    expect(find.byType(NoteDialog), findsNothing);
    expect(sent, 0);
    await tester.tap(find.byTooltip('取消选页'));
    await tester.pumpAndSettle();
    expect(find.byType(LibraryScreen), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'submission is single-flight and failure leaves the page retryable',
    (tester) async {
      final repo = await repository();
      final inFlight = Completer<void>();
      var attempts = 0;
      await mount(tester, repo, Completer<void>(), (_) async {
        attempts++;
        if (attempts == 1) await inFlight.future;
      });
      await choose(tester, 'first');
      final send = find.byKey(const ValueKey('relay-send-page'));
      await tester.tap(send);
      await tester.pump();
      await tester.tap(send);
      await tester.pump();
      expect(attempts, 1);
      inFlight.completeError(StateError('连接已断开'));
      await tester.pumpAndSettle();
      expect(find.text('回传失败，请重试。'), findsOneWidget);
      expect(find.textContaining('连接已断开'), findsNothing);
      expect(find.textContaining('StateError'), findsNothing);
      await tester.tap(send);
      await tester.pumpAndSettle();
      expect(attempts, 2);
      expect(find.byType(NoteDialog), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('catalog changes invalidate the original selection', (
    tester,
  ) async {
    final repo = await repository();
    var sent = 0;
    await mount(tester, repo, Completer<void>(), (_) async {
      sent++;
    });
    await choose(tester, 'first');
    await repo.saveNotebook(
      repo.notebook('relay-note')!.copyWith(pages: [page('replacement')]),
    );
    await tester.pumpAndSettle();
    expect(find.text('笔记已更新，请关闭后重新选页。'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.byKey(const ValueKey('relay-send-page')))
          .onPressed,
      isNull,
    );
    expect(sent, 0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('expiration removes only its own dialog beneath another route', (
    tester,
  ) async {
    final repo = await repository();
    final ended = Completer<void>();
    final navigator = GlobalKey<NavigatorState>();
    var sent = 0;
    await mount(tester, repo, ended, (_) async {
      sent++;
    }, navigator: navigator);
    unawaited(
      navigator.currentState!.push<void>(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('其他页面')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    ended.complete();
    await tester.pumpAndSettle();
    expect(find.text('其他页面'), findsOneWidget);
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.byType(NoteDialog), findsNothing);
    expect(find.byType(LibraryScreen), findsOneWidget);
    expect(sent, 0);
    await tester.pumpWidget(const SizedBox());
  });

  for (final successFirst in [false, true]) {
    testWidgets('pending send closes its own dialog after outer route removal '
        '(success first: $successFirst)', (tester) async {
      final repo = await repository();
      final ended = Completer<void>();
      final sent = Completer<void>();
      final navigator = GlobalKey<NavigatorState>();
      var attempts = 0;
      await mount(tester, repo, ended, (_) async {
        attempts++;
        await sent.future;
      }, navigator: navigator);
      final outer = ModalRoute.of(tester.element(find.byType(LibraryScreen)))!;
      await choose(tester, 'first');
      await tester.tap(find.byKey(const ValueKey('relay-send-page')));
      await tester.pump();
      expect(attempts, 1);
      // The host only owns the outer library route, not the modal dialog.
      navigator.currentState!.removeRoute(outer);
      if (successFirst) {
        sent.complete();
        ended.complete();
      } else {
        ended.complete();
        sent.complete();
      }
      await tester.pumpAndSettle();
      expect(find.byType(NoteDialog), findsNothing);
      expect(find.byType(LibraryScreen), findsNothing);
      expect(find.text('开始选页'), findsOneWidget);
      expect(navigator.currentState!.canPop(), isFalse);
      expect(attempts, 1);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('narrow large-text selection keeps actions reachable', (
    tester,
  ) async {
    final repo = await repository();
    final capture = GlobalKey();
    await mount(
      tester,
      repo,
      Completer<void>(),
      (_) async {},
      narrow: true,
      capture: capture,
    );
    await choose(tester, 'first');
    await tester.pumpAndSettle();
    expect(find.text('回传此页').hitTestable(), findsOneWidget);
    expect(find.text('取消选页').hitTestable(), findsOneWidget);
    if (const bool.fromEnvironment('IMAGE_RELAY_CAPTURE') ||
        Platform.environment['IMAGE_RELAY_CAPTURE'] == 'true') {
      await tester.runAsync(
        () => saveTestFrame(
          capture,
          'artifacts/reports/image-relay/page-choice-narrow.jpg',
          jpegQuality: 82,
        ),
      );
    }
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
