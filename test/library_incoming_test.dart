import 'dart:convert';
import 'dart:ui' as ui;

import 'support/test_view.dart';
import 'support/editor_navigation.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'incoming file while editing is saved without stacking a second editor',
    (tester) async {
      tester.useView(const Size(1400, 1000));
      const channel = MethodChannel('lightweight_notes/files');
      final pending = <Map<String, Object>>[];
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        if (call.method == 'getPendingFiles') {
          final result = List.of(pending);
          pending.clear();
          return result;
        }
        return null;
      });
      addTearDown(
        () => binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );
      final store = MemoryKeyValueStore();
      final repo = await LibraryRepository.open(store: store);
      final editing = await repo.createNotebook('正在书写');
      await tester.pumpWidget(NotesApp(repository: repo));
      await tester.pumpAndSettle();
      await tester.tap(find.text('正在书写'));
      await tester.pumpAndSettle();
      expect(find.byType(EditorScreen, skipOffstage: false), findsOneWidget);

      final bytes = const SafeArchiveCodec().encode(
        LibrarySnapshot(
          notebooks: [
            Notebook(
              id: 'incoming_note',
              title: '传入资料',
              pages: [NotePage(id: 'incoming_page')],
            ),
          ],
          folders: [],
          settings: {},
          assets: {},
          assetBytes: {},
        ),
        backup: false,
      );
      pending.add({'name': '传入资料.dlnote', 'data': bytes});
      pending.add({
        'name': '讲义.MD',
        'data': utf8.encode('# 复习\n\n## 极限\n\n练习正文'),
      });
      await binding.defaultBinaryMessenger.handlePlatformMessage(
        channel.name,
        const StandardMethodCodec().encodeMethodCall(
          const MethodCall('incomingFiles'),
        ),
        (_) {},
      );
      // The stream uses the widget's fake clock; archive decoding uses a real
      // isolate. Give both schedulers a chance to finish without a fixed wait.
      for (var i = 0; i < 100 && repo.notebooks.length < 3; i++) {
        await tester.pump(const Duration(milliseconds: 20));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
      }
      expect(pending, isEmpty);
      await tester.pumpAndSettle();

      expect(repo.notebooks.map((n) => n.title), containsAll(['正在书写', '传入资料']));
      expect(find.byType(EditorScreen, skipOffstage: false), findsOneWidget);
      final paper = repo.notebooks.singleWhere((n) => n.title == '讲义');
      expect(paper.pages.first.background.kind, BackgroundKind.markdown);
      expect(paper.chapters.single.children.single.title, '极限');
      expect(
        utf8.decode(
          (await repo.readAsset(paper.pages.first.background.assetId!))!,
        ),
        contains('练习正文'),
      );
      // The immersive toolbar no longer repeats the title over the canvas.
      // Verify the actual editor identity: incoming files must not replace it.
      expect(
        tester.widget<EditorScreen>(find.byType(EditorScreen)).notebook.id,
        editing.id,
      );
      final backup = await tester.runAsync(repo.exportBackup);
      Future<void> offerBackup(Uint8List data) async {
        pending.add({'name': '传入 备份.dlbackup', 'data': data});
        await binding.defaultBinaryMessenger.handlePlatformMessage(
          channel.name,
          const StandardMethodCodec().encodeMethodCall(
            const MethodCall('incomingFiles'),
          ),
          (_) {},
        );
        final prompt = find.text('合并传入的完整备份？');
        for (var i = 0; i < 100 && prompt.evaluate().isEmpty; i++) {
          await tester.pump(const Duration(milliseconds: 20));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
        }
        await tester.pumpAndSettle();
        expect(prompt, findsOneWidget);
      }

      await offerBackup(backup!);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(repo.notebooks, hasLength(3));
      expect(
        tester.widget<EditorScreen>(find.byType(EditorScreen)).notebook.id,
        editing.id,
      );
      final editor = tester.widget<NoteCanvas>(find.byType(NoteCanvas)).editor;
      final pageId = editor.page.id;
      await offerBackup(
        const SafeArchiveCodec().encode(
          LibrarySnapshot(
            notebooks: [
              Notebook(
                id: 'extra',
                title: '补充讲义',
                pages: [NotePage(id: 'extra-page')],
              ),
            ],
            folders: [],
            settings: {},
            assets: {},
            assetBytes: {},
          ),
          backup: true,
        ),
      );
      await tester.tap(find.text('确定'));
      for (var i = 0; i < 100 && repo.notebooks.length < 4; i++) {
        await tester.pump(const Duration(milliseconds: 20));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
      }
      await tester.pumpAndSettle();
      expect(repo.notebooks, hasLength(4));
      final merged = repo.notebooks.singleWhere((n) => n.title == '补充讲义');
      expect(merged.id, isNot('extra'));
      expect(
        tester.widget<NoteCanvas>(find.byType(NoteCanvas)).editor,
        same(editor),
      );
      expect(editor.page.id, pageId);
      editor.toggleBookmark();
      final pen = await tester.startGesture(
        tester.getCenter(find.byKey(const ValueKey('note-canvas'))),
        kind: ui.PointerDeviceKind.stylus,
      );
      await pen.moveBy(const Offset(30, 20));
      await pen.moveBy(const Offset(40, -45));
      await pen.up();
      await tester.pumpAndSettle();
      final stroke = editor.page.objects.single;
      expect(stroke.type, ObjectType.ink);
      await tapReturnToLibrary(tester);
      await tester.pumpAndSettle();
      expect(find.byType(EditorScreen, skipOffstage: false), findsNothing);
      expect(find.text('传入资料'), findsOneWidget);
      expect(find.text('补充讲义'), findsOneWidget);
      expect(repo.notebook(editing.id)!.pages.first.bookmarked, isTrue);
      expect(repo.notebook(merged.id)!.pages.single.bookmarked, isFalse);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await repo.flushOrThrow();
      await repo.close();
      final reopened = await LibraryRepository.open(store: store);
      final page = reopened.notebook(editing.id)!.pages.first;
      expect(page.id, pageId);
      expect(page.objects.single.toJson(), stroke.toJson());
      expect(reopened.notebook(merged.id)!.pages.single.objects, isEmpty);
      await reopened.close();
    },
  );
}
