import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/ui/file_delivery_actions.dart';
import 'package:lightweight_notes/ui/notebook_export.dart';
import 'package:material_ui/material_ui.dart';

import 'support/export_preview.dart';

Notebook _note() => Notebook(
  id: 'export-optional-preferences',
  title: 'Export',
  pages: [
    NotePage(
      id: 'page',
      width: 100,
      height: 100,
      objects: [
        NoteObject(id: 'shape', type: ObjectType.shape, width: 20, height: 20),
      ],
    ),
  ],
);

Future<FileDeliveryActions> _open(
  WidgetTester tester,
  LibraryRepository repo,
  MediaService media, {
  Future<Notebook?> Function()? settleInput,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => showNotebookExport(
              context,
              repo: repo,
              media: media,
              notebook: _note(),
              settleInput: settleInput,
            ),
            child: const Text('Export'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Export'));
  await tester.pump();
  await settleExportPreview(tester);
  return tester.widget<FileDeliveryActions>(find.byType(FileDeliveryActions));
}

// The repository serial queue belongs to the widget clock; native image
// decoding also needs turns on the real event loop.
Future<T> _settle<T>(WidgetTester tester, Future<T> operation) async {
  var finished = false;
  final result = operation.whenComplete(() => finished = true);
  for (var i = 0; i < 200 && !finished; i++) {
    await tester.pump(const Duration(milliseconds: 16));
    if (!finished) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
  }
  expect(finished, isTrue, reason: 'Export did not settle');
  return result;
}

void main() {
  testWidgets('preference failure preserves generated export with a warning', (
    tester,
  ) async {
    final store = MemoryKeyValueStore();
    final repo = await LibraryRepository.open(store: store);
    final media = MediaService(repo);
    final actions = await _open(tester, repo, media);
    store.failNextCommit = true;
    final file = await _settle(tester, actions.prepare(false));
    expect(file, isNotNull);
    expect(file!.filename, 'Export.pdf');
    expect(file.mimeType, 'application/pdf');
    expect(file.bytes.take(4), [0x25, 0x50, 0x44, 0x46]);
    await tester.pump();
    expect(find.text('导出选项未记住'), findsOneWidget);
    expect(repo.settings, isEmpty);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    media.dispose();
    await repo.close();
  });

  testWidgets(
    'failed required export does not save preferences or return a file',
    (tester) async {
      final store = MemoryKeyValueStore();
      final repo = await LibraryRepository.open(store: store);
      final media = MediaService(repo);
      final actions = await _open(
        tester,
        repo,
        media,
        settleInput: () async =>
            _note().copyWith(pages: [NotePage(id: 'blank')]),
      );
      final before = store.commitCount;
      await _settle(
        tester,
        expectLater(actions.prepare(false), throwsFormatException),
      );
      expect(store.commitCount, before);
      expect(repo.settings, isEmpty);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      media.dispose();
      await repo.close();
    },
  );

  testWidgets('replacement restore invalidates export while settling input', (
    tester,
  ) async {
    final store = MemoryKeyValueStore();
    final repo = await LibraryRepository.open(store: store);
    final media = MediaService(repo);
    final backup = await _settle(tester, repo.exportBackup());
    final actions = await _open(
      tester,
      repo,
      media,
      settleInput: () async {
        await repo.restoreBackup(backup, replace: true);
        return _note();
      },
    );
    expect(await _settle(tester, actions.prepare(false)), isNull);
    expect(repo.settings, isEmpty);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    media.dispose();
    await repo.close();
  });
}
