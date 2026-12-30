import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/continuous_layout.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

import '../test/support/test_frame.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final policy = binding.framePolicy;
    binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
    try {
      runApp(const SizedBox.shrink());
      await binding.waitUntilFirstFrameRasterized.timeout(
        const Duration(seconds: 10),
      );
    } finally {
      binding.framePolicy = policy;
    }
  });

  testWidgets('Windows paper resize and spacing survive disk reopen', (
    tester,
  ) async {
    expect(Platform.isWindows, isTrue);
    final data = Platform.environment['DONRANNOTE_DATA_DIR'];
    expect(
      data,
      isNotEmpty,
      reason: 'An isolated native-engine data directory is required',
    );
    final root = Directory(data!).absolute;
    const marker = '/build/tool-temp/windows-native-engine/';
    final resolved = (await root.resolveSymbolicLinks()).replaceAll('\\', '/');
    expect(resolved, contains(marker), reason: 'Never open daily user storage');
    final project = resolved.substring(0, resolved.indexOf(marker));
    expect(File('$project/tool/test_windows_engine.ps1').existsSync(), isTrue);
    expect(
      await root
          .list()
          .where((f) => !f.path.endsWith('window-placement-v1.dat'))
          .toList(),
      isEmpty,
      reason: 'Use a fresh directory for each run; do not reuse an existing library',
    );
    const files = MethodChannel('lightweight_notes/files');
    expect(
      await files.invokeListMethod<Object?>('getPendingFiles'),
      isEmpty,
      reason: 'Do not import files queued by the daily application',
    );

    var repo = await LibraryRepository.open();
    expect(repo.notebooks, isEmpty);
    final media = MediaService(repo);
    final imported = await media.importDroppedPaper(
      utf8.encode(
        '# 连续函数与极限\n\n${List.generate(90, (i) => '## 练习 ${i + 1}\n\n比较相邻两项并证明数列单调有界。写出完整的推导过程，说明极限存在的条件。').join('\n\n')}',
      ),
      '原生纸张验收.md',
    );
    media.dispose();
    final created = await repo.createNotebook('原生纸张与阅读验收');
    final annotation = NoteObject(
      id: 'original-annotation',
      type: ObjectType.ink,
      points: const [InkPoint(480, 700), InkPoint(520, 750)],
    );
    final note = created.copyWith(
      pages: [
        imported.pages.first.copyWith(objects: [annotation]),
        ...imported.pages.skip(1),
      ],
      chapters: imported.chapters,
    );
    expect(note.pages.length, greaterThan(2));
    await repo.saveNotebook(note);
    await repo.flushOrThrow();
    final boundary = GlobalKey();
    Future<void> mount() async {
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: NotesApp(repository: repo),
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> settle() async {
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 30));
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await tester.pumpAndSettle();
    }

    Future<void> tap(Finder finder) async {
      await tester.ensureVisible(finder.first);
      await tester.pumpAndSettle();
      await tester.tap(finder.first);
      await settle();
    }

    Future<void> capture(String stage) async {
      await saveTestFrame(
        boundary,
        '$project/artifacts/reports/verification/paper-reading/windows-native-$stage.jpg',
        jpegQuality: 88,
        rawRgba: true,
      );
    }

    await mount();
    await tap(find.text(note.title));
    final canvas = tester.widget<NoteCanvas>(find.byType(NoteCanvas));
    final editor = canvas.editor;
    expect(
      canvas.media.markdown.cached(editor.page),
      isNotNull,
      reason: 'The lesson must actually render in the Windows engine',
    );
    await capture('before');
    await tap(find.byTooltip('更多工具'));
    await tap(find.byTooltip('笔记与页面'));
    await tap(find.byTooltip('纸张样式'));
    await tap(find.byTooltip('应用到'));
    await tap(find.text('当前页'));
    await tap(find.byKey(const ValueKey('paper-size-A5')));
    expect(editor.notebook.pages.first.size, const Size(420, 595));
    expect(
      editor.notebook.pages
          .skip(1)
          .every((p) => p.size == const Size(595, 842)),
      isTrue,
    );
    expect(editor.notebook.pages.first.id, note.pages.first.id);
    expect(
      editor.notebook.pages.first.objects.single.toJson(),
      annotation.toJson(),
    );
    for (var i = 1; i < note.pages.length; i++) {
      expect(editor.notebook.pages[i].id, note.pages[i].id);
    }
    await capture('a5-sidebar');
    final input = find.byKey(const ValueKey('page-gap-input'));
    await tester.ensureVisible(input);
    await tester.enterText(input, '48');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settle();
    expect(editor.notebook.pageGap, 48);
    final layout = ContinuousPageLayout.forNotebook(editor.notebook);
    expect(layout.bounds[1].top - layout.bounds[0].bottom, 48);
    await capture('spacing-sidebar');
    await tap(find.byTooltip('关闭笔记与页面'));
    expect(canvas.media.markdown.cached(editor.page), isNotNull);
    await capture('final');
    await tap(find.byTooltip('返回笔记库'));
    await repo.flushOrThrow();
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    await repo.close();

    repo = await LibraryRepository.open();
    final reopened = await repo.loadNotebook(note.id);
    expect(reopened.pageGap, 48);
    expect(reopened.pages.first.size, const Size(420, 595));
    expect(
      reopened.pages.skip(1).every((p) => p.size == const Size(595, 842)),
      isTrue,
    );
    expect(reopened.pages.first.objects.single.toJson(), annotation.toJson());
    await mount();
    await tap(find.text(note.title));
    await tap(find.byTooltip('更多工具'));
    await tap(find.byTooltip('笔记与页面'));
    await tester.ensureVisible(input);
    await settle();
    expect(tester.widget<TextField>(input).controller!.text, '48');
    await capture('reopened');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    await repo.close();
  });
}
