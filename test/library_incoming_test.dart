import 'dart:convert';

import 'support/editor_navigation.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'incoming file while editing is saved without stacking a second editor',
    (tester) async {
      tester.view.physicalSize = const Size(1400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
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
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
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
      await tapReturnToLibrary(tester);
      await tester.pumpAndSettle();
      expect(find.byType(EditorScreen, skipOffstage: false), findsNothing);
      expect(find.text('传入资料'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    },
  );
}
