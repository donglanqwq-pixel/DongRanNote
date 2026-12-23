import 'support/font_fixtures.dart';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/note_names.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/new_note_dialog.dart';
import 'package:lightweight_notes/ui/note_dialog.dart';

void main() {
  test('curated names avoid collisions and continue with short suffixes', () {
    expect(suggestNoteName([]), '窗边一页');
    expect(suggestNoteName(noteNameIdeas), '窗边一页 · 2');
    expect(suggestNoteName([...noteNameIdeas, '窗边一页 · 2']), '灯下几行 · 2');
    expect(Notebook.blank().title, '窗边一页');
  });
  test(
    'blank creation picks names; old and explicit titles survive restart',
    () async {
      final store = MemoryKeyValueStore();
      final repo = await LibraryRepository.open(store: store);
      final old = await repo.createNotebook('未命名笔记');
      final a = await repo.createNotebook('');
      final b = await repo.createNotebook('  ');
      expect(a.title, isNot(b.title));
      expect(a.title, isNot('未命名笔记'));
      final reopened = await LibraryRepository.open(store: store);
      expect(reopened.notebook(old.id)!.title, '未命名笔记');
      expect(reopened.notebook(a.id)!.title, a.title);
      final imported = await reopened.importNative(
        await repo.exportNative(old.id),
      );
      expect(imported.title, '未命名笔记');
    },
  );
  testWidgets('shuffle never repeats with one free name or a full pool', (
    tester,
  ) async {
    for (final existing in [noteNameIdeas.take(11).toList(), noteNameIdeas]) {
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showNewNoteDialog(context, existing),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      String current() => tester
          .widget<TextField>(find.byKey(const ValueKey('new-note-name')))
          .controller!
          .text;
      final names = <String>{current()};
      for (var i = 0; i < 15; i++) {
        await tester.tap(find.text('换一个'));
        await tester.pumpAndSettle();
        final name = current();
        expect(existing, isNot(contains(name)));
        expect(names.add(name), isTrue);
      }
      expect(names.any((name) => name.contains(' · ')), isTrue);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
    }
  });
  for (final dark in [false, true]) {
    testWidgets(
      'warm library and naming cancel at narrow large text dark=$dark',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = 1.6;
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
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        await repo.saveSettings({
          ...repo.settings,
          'theme': dark ? 'dark' : 'light',
        });
        final boundary = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: NotesApp(repository: repo),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('从这一页开始'), findsOneWidget);
        await tester.tap(find.text('开始写'));
        await tester.pumpAndSettle();
        expect(find.text('起个名字'), findsOneWidget);
        expect(find.text('窗边一页'), findsOneWidget);
        tester.view.viewInsets = const FakeViewPadding(bottom: 320);
        addTearDown(tester.view.resetViewInsets);
        await tester.pumpAndSettle();
        expect(find.text('换一个').hitTestable(), findsOneWidget);
        expect(
          find
              .descendant(
                of: find.byType(NoteDialog),
                matching: find.text('开始写'),
              )
              .hitTestable(),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        await tester.runAsync(() async {
          final image =
              await (boundary.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage();
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          final file = File(
            'artifacts/reports/verification/donglan/naming-${dark ? 'dark' : 'light'}-1.6.png',
          );
          await file.parent.create(recursive: true);
          await file.writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
        tester.view.resetViewInsets();
        await tester.pumpAndSettle();
        await tester.tap(find.text('换一个'));
        await tester.pumpAndSettle();
        expect(find.text('灯下几行'), findsOneWidget);
        expect(repo.notebooks, isEmpty);
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        expect(repo.notebooks, isEmpty);
        // Barrier and system back both abandon only the naming draft.
        await tester.tap(find.text('开始写'));
        await tester.pumpAndSettle();
        await tester.tapAt(const Offset(5, 5));
        await tester.pumpAndSettle();
        expect(find.byType(NoteDialog), findsNothing);
        expect(repo.notebooks, isEmpty);
        await tester.tap(find.text('开始写'));
        await tester.pumpAndSettle();
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byType(NoteDialog), findsNothing);
        expect(repo.notebooks, isEmpty);
        await tester.tap(find.text('开始写'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('new-note-name')),
          '  ',
        );
        await tester.tap(
          find.descendant(
            of: find.byType(NoteDialog),
            matching: find.text('开始写'),
          ),
        );
        await tester.pumpAndSettle();
        expect(repo.notebooks.single.title, '窗边一页');
        expect(tester.takeException(), isNull);
      },
    );
  }
}
