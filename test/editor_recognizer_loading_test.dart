import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

void main() {
  testWidgets(
    'closing while the model loads does not update a disposed editor',
    (tester) async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final note = await repo.createNotebook('Close during loading');
      try {
        await tester.pumpWidget(
          MaterialApp(
            home: EditorScreen(repository: repo, notebook: note),
          ),
        );
        final dynamic disposedState = tester.state(find.byType(EditorScreen));
        await tester.pumpWidget(const SizedBox());
        // Keep the originating fake-async zone alive until the shared load
        // finishes. A fixed wall-clock sleep can leave its continuations in
        // a dead test zone and poison the next test's cached asset/model future.
        await tester.pumpWidget(
          MaterialApp(
            home: EditorScreen(repository: repo, notebook: note),
          ),
        );
        final dynamic replacement = tester.state(find.byType(EditorScreen));
        for (var i = 0; i < 100 && replacement.recognizer == null; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        expect(replacement.recognizer?.available, isTrue);
        expect(disposedState.mounted, isFalse);
        expect(disposedState.recognizer, isNull);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await repo.close();
      }
    },
  );

  testWidgets(
    'disabled smart erase loads only when enabled and keeps its model',
    (tester) async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      await repo.saveSettings({'smartErase': false});
      final note = await repo.createNotebook('Recognizer loading');
      try {
        await tester.pumpWidget(
          MaterialApp(
            home: EditorScreen(repository: repo, notebook: note),
          ),
        );
        final dynamic state = tester.state(find.byType(EditorScreen));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
        expect(state.recognizer, isNull);

        await repo.saveSettings({'smartErase': true});
        await tester.pump();
        for (var i = 0; i < 100 && state.recognizer == null; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        final recognizer = state.recognizer;
        expect(recognizer, isNotNull);
        expect(recognizer.available, isTrue);
        expect(recognizer.modelKind, 'unified_forest');
        expect(
          tester.widget<NoteCanvas>(find.byType(NoteCanvas)).recognizer,
          same(recognizer),
        );

        await repo.saveSettings({'smartErase': false});
        await tester.pump();
        await repo.saveSettings({'smartErase': true});
        await tester.pump();
        expect(state.recognizer, same(recognizer));
        expect(
          tester.widget<NoteCanvas>(find.byType(NoteCanvas)).recognizer,
          same(recognizer),
        );
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await repo.close();
      }
    },
  );

  testWidgets(
    'reopening uses a ready model but an independent inference session',
    (tester) async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final first = await repo.createNotebook('First model session');
      final second = await repo.createNotebook('Second model session');
      try {
        await tester.pumpWidget(
          MaterialApp(
            home: EditorScreen(
              key: const ValueKey('first-session'),
              repository: repo,
              notebook: first,
            ),
          ),
        );
        final dynamic firstState = tester.state(find.byType(EditorScreen));
        for (var i = 0; i < 100 && firstState.recognizer == null; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        final firstRecognizer = firstState.recognizer;
        expect(firstRecognizer?.available, isTrue);
        await tester.pumpWidget(
          MaterialApp(
            home: EditorScreen(
              key: const ValueKey('second-session'),
              repository: repo,
              notebook: second,
            ),
          ),
        );
        final dynamic secondState = tester.state(find.byType(EditorScreen));
        // No real async wait: the new editor already has its classifier at
        // mount, rather than launching another parse and rebuilding later.
        expect(secondState.recognizer?.available, isTrue);
        expect(secondState.recognizer, isNot(same(firstRecognizer)));
        expect(
          tester.widget<NoteCanvas>(find.byType(NoteCanvas)).recognizer,
          same(secondState.recognizer),
        );
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await repo.close();
      }
    },
  );
}
