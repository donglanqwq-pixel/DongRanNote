import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/paper_space.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/ui/ink_replay_dialog.dart';
import 'package:lightweight_notes/ui/note_dialog_route.dart';
import 'package:material_ui/material_ui.dart';

import 'support/font_fixtures.dart';
import 'support/test_frame.dart';
import 'support/test_view.dart';

EditorController _page() {
  final editor = EditorController(
    Notebook(
      id: 'sheet',
      title: '代换',
      pages: [
        NotePage(
          id: 'p',
          width: 420,
          height: 500,
          objects: [
            NoteObject(
              id: 'q',
              type: ObjectType.text,
              text: '1. 求数列极限',
              width: 280,
              height: 32,
              position: const Offset(36, 38),
            ),
          ],
        ),
      ],
    ),
  );
  addTearDown(editor.dispose);
  return editor;
}

void _write(EditorController editor) {
  for (var line = 0; line < 3; line++) {
    editor.addInk([
      for (var i = 0; i < 24; i++)
        InkPoint(
          64 + 6.0 * i,
          104 + 40.0 * line + (i - 12) * (i - 12) / 9,
          time: 1300.0 * line + (i < 12 ? i * 12.0 : 800.0 + i * 12),
        ),
    ], const BrushPreset());
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(
    () => loadTestFonts([
      FixtureFont.sans,
      FixtureFont.genericSans,
      FixtureFont.lucide,
    ]),
  );

  test(
    'replay uses real edits and sample times; a fork preserves both answers',
    () {
      final editor = _page();
      _write(editor);
      final original = editor.page;
      expect(
        editor.erase(const [
          Offset(136, 144),
          Offset(140, 145),
        ], wholeStroke: true),
        isTrue,
      );
      final result = editor.page;
      final replay = InkReplay(editor);
      expect(replay.length, 4);
      expect(replay.step(3).label, '擦除笔迹');
      expect(replay.step(3).paper.objects, original.objects);
      expect(replay.step(4).paper.objects, result.objects);
      final partial = replay.step(0).partial(.5)!;
      expect(partial.points.last.time, lessThan(200));
      expect(
        partial.points.length,
        lessThan(original.objects[1].points.length),
      );
      final fork = replay.branch(2);
      expect(fork.objects, hasLength(3));
      expect(
        fork.objects
            .map((o) => o.id)
            .toSet()
            .intersection(result.objects.map((o) => o.id).toSet()),
        isEmpty,
      );
      expect(fork.objects.last.points, original.objects[2].points);
      expect(fork.switchFace(0).objects, result.objects);
      editor.changePaper(fork, '从回看新建纸面');
      editor.undo();
      expect(editor.page.toJson(), result.toJson());
      editor.redo();
      expect(editor.page.toJson(), fork.toJson());
      final loaded = EditorController(
        Notebook.fromJson(editor.notebook.toJson()),
      );
      addTearDown(loaded.dispose);
      final older = InkReplay(loaded);
      expect(older.existingStrokes, 2);
      expect(older.length, 2);
      expect(older.step(0).paper.objects.single.text, '1. 求数列极限');
      expect(older.step(1).label, contains('图层顺序'));
      expect(older.step(2).paper.objects, hasLength(3));
    },
  );

  test('no operations from another face after changing sheet', () {
    final editor = _page();
    _write(editor);
    editor.changePaper(editor.page.addFace(), '新建纸面');
    expect(InkReplay(editor).hasInk, isFalse);
    _write(editor);
    expect(InkReplay(editor).length, 3);
    editor.changePaper(editor.page.insertFold(80, 140), '折叠');
    final replay = InkReplay(editor);
    expect(replay.existingStrokes, 3);
    expect(replay.branch(1).folds, editor.page.folds);
  });

  for (final compact in [false, true]) {
    testWidgets('replay controls, play, scrub and branch compact=$compact', (
      tester,
    ) async {
      tester.useView(
        compact ? const Size(358, 790) : const Size(1080, 848),
        textScale: compact ? 1.6 : 1,
        safeArea: const FakeViewPadding(top: 24, bottom: 20),
      );
      final editor = _page();
      _write(editor);
      final repo = (await tester.runAsync(
        () => LibraryRepository.open(store: MemoryKeyValueStore()),
      ))!;
      final media = MediaService(repo);
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        media.dispose();
        await tester.runAsync(repo.close);
      });
      NotePage? fork;
      final boundary = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: ThemeData(
              brightness: compact ? Brightness.dark : Brightness.light,
              fontFamily: 'NotoSansSC',
            ),
            home: Scaffold(
              body: Builder(
                builder: (context) => Center(
                  child: FilledButton(
                    onPressed: () async {
                      fork = await showNoteDialog<NotePage>(
                        context: context,
                        builder: (_) => InkReplayDialog(
                          replay: InkReplay(editor),
                          media: media,
                        ),
                      );
                    },
                    child: const Text('回看'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('回看'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('播放笔迹'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.byTooltip('暂停回看'));
      await tester.pumpAndSettle();
      expect(find.text('0 / 3'), findsOneWidget);
      await tester.tap(find.byTooltip('后一步'));
      await tester.pumpAndSettle();
      expect(find.text('1 / 3'), findsOneWidget);
      await tester.tap(find.byTooltip('后一步'));
      await tester.pumpAndSettle();
      if (const bool.fromEnvironment('PAPER_WORKSPACE_CAPTURE')) {
        await tester.runAsync(
          () => saveTestFrame(
            boundary,
            'artifacts/reports/paper-space/ink-replay-${compact ? 'narrow' : 'wide'}.jpg',
            jpegQuality: 86,
            rawRgba: true,
          ),
        );
      }
      await tester.tap(find.text('从这里新建纸面'));
      await tester.pumpAndSettle();
      expect(fork!.objects, hasLength(3));
      expect(fork!.switchFace(0).objects, hasLength(4));
      expect(editor.page.faces, isEmpty);
    });
  }
}
