import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/platform/close_guard.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/library_screen.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:lightweight_notes/ui/settings_screen.dart' as settings;
// ignore: depend_on_referenced_packages
import 'package:share_plus_platform_interface/share_plus_platform_interface.dart';

class _SharePlatform extends SharePlatform {
  final calls = <ShareParams>[];
  ShareResultStatus status = ShareResultStatus.success;
  Object? error;

  @override
  Future<ShareResult> share(ShareParams params) async {
    calls.add(params);
    if (error != null) throw error!;
    return ShareResult('', status);
  }
}

Future<void> _shareAndClose(
  WidgetTester tester,
  _SharePlatform platform,
) async {
  for (var i = 0; i < 100 && find.text('分享').evaluate().isEmpty; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  await tester.pumpAndSettle();
  expect(platform.calls, isEmpty);
  expect(find.text('保存文件'), findsOneWidget);
  await tester.tap(find.text('分享'));
  for (var i = 0; i < 150; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 20));
    final close = find.widgetWithText(TextButton, '关闭');
    if (platform.calls.isNotEmpty &&
        close.evaluate().isNotEmpty &&
        tester.widget<TextButton>(close).onPressed != null) {
      break;
    }
  }
  await tester.pumpAndSettle();
  expect(platform.calls, hasLength(1));
  // Native completion leaves its anchor and panel alive.
  expect(find.text('分享'), findsOneWidget);
  await tester.tap(find.text('关闭'));
  await tester.pumpAndSettle();
}

void main() {
  final platform = _SharePlatform();
  SharePlatform.instance = platform;
  setUp(() {
    platform.calls.clear();
    platform.status = ShareResultStatus.success;
    platform.error = null;
  });

  for (final entry in ['library', 'editor', 'backup']) {
    testWidgets('$entry offers explicit sharing before exporting', (
      tester,
    ) async {
      final repository = await LibraryRepository.open(
        store: MemoryKeyValueStore(),
      );
      final note = await repository.createNotebook('直接分享');
      final Widget screen = switch (entry) {
        'library' => LibraryScreen(repository: repository),
        'editor' => EditorScreen(repository: repository, notebook: note),
        _ => settings.SettingsScreen(repository: repository),
      };
      await tester.pumpWidget(MaterialApp(home: screen));
      await tester.pumpAndSettle();
      final dynamic state = tester.state(find.byWidget(screen));
      final revision = repository.committedExchangeRevision;
      final Future<void> exporting = switch (entry) {
        'editor' => state.export(native: true) as Future<void>,
        'library' => state.noteAction(
          'export',
          repository.catalogEntry(note.id)!,
        ) as Future<void>,
        _ => state.backup() as Future<void>,
      };
      await _shareAndClose(tester, platform);
      await exporting;
      expect(platform.calls, hasLength(1));
      final params = platform.calls.single;
      final filename = params.fileNameOverrides!.single;
      expect(filename, endsWith(entry == 'backup' ? '.dlbackup' : '.dlnote'));
      expect(params.sharePositionOrigin!.isEmpty, isFalse);
      final archive = const SafeArchiveCodec().decode(
        await params.files!.single.readAsBytes(),
        expectBackup: entry == 'backup',
      );
      expect(archive.snapshot.notebooks.single.title, note.title);
      expect(
        repository.committedExchangeRevision,
        revision,
        reason: 'sharing does not create a notebook edit',
      );
      expect(find.text('备份已存好。'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      // The export queue completes in runAsync; drain it in the same real zone.
      await tester.runAsync(repository.close);
    });
  }

  for (final status in [
    ShareResultStatus.success,
    ShareResultStatus.dismissed,
  ]) {
    testWidgets(
      'rescue exports unsaved memory and keeps close protection: ${status.name}',
      (tester) async {
        final store = MemoryKeyValueStore();
        final repository = await LibraryRepository.open(store: store);
        final note = await repository.createNotebook('未保存分享');
        await tester.pumpWidget(
          MaterialApp(
            home: EditorScreen(repository: repository, notebook: note),
          ),
        );
        await tester.pumpAndSettle();
        final canvas = tester.widget<NoteCanvas>(find.byType(NoteCanvas));
        store.failNextCommit = true;
        canvas.editor.addObject(
          NoteObject(id: 'unsaved', type: ObjectType.text, text: '内存当前稿'),
        );
        await tester.pump(const Duration(minutes: 2));
        await tester.pumpAndSettle();
        expect(find.textContaining('当前修改尚未保存'), findsOneWidget);
        final dynamic state = tester.state(find.byType(EditorScreen));
        platform.status = status;
        final exporting = state.exportCurrentEdits() as Future<void>;
        await _shareAndClose(tester, platform);
        await exporting;
        expect(platform.calls, hasLength(1));
        final params = platform.calls.single;
        expect(params.fileNameOverrides, ['未保存分享-当前编辑.dlnote']);
        final archive = const SafeArchiveCodec().decode(
          await params.files!.single.readAsBytes(),
        );
        expect(
          archive.snapshot.notebooks.single.pages.first.objects.single.text,
          '内存当前稿',
        );
        expect(repository.notebook(note.id)!.pages.first.objects, isEmpty);
        expect(find.textContaining('当前修改尚未保存'), findsOneWidget);
        expect(appCloseGuards.hasPendingChanges, isTrue);
        await tester.runAsync(() async {
          await expectLater(appCloseGuards.prepareToClose(), throwsStateError);
        });
        if (status == ShareResultStatus.dismissed) {
          expect(find.textContaining('已生成当前编辑的可编辑副本'), findsNothing);
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        // The export queue completes in runAsync; drain it in the same real zone.
        await tester.runAsync(repository.close);
      },
    );
  }
}
