import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/ui/editor_dialogs.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/export_preferences.dart';
import 'package:lightweight_notes/data/export_service.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/note_dialog.dart';

void main() {
  test(
    'equivalent nested preferences do not write again, including queued calls',
    () async {
      final store = MemoryKeyValueStore();
      final repo = await LibraryRepository.open(store: store);
      addTearDown(repo.close);
      var notifications = 0;
      repo.preferences.addListener(() => notifications++);
      final before = store.commitCount;
      final first = repo.saveSettings({
        'export': {
          'format': 'pdf',
          'pages': [1, 2],
          'optional': null,
        },
      });
      final second = repo.saveSettings({
        'export': {
          'optional': null,
          'pages': [1, 2],
          'format': 'pdf',
        },
      });
      await Future.wait([first, second]);
      expect(store.commitCount, before + 1);
      expect(notifications, 1);
      await repo.saveSettings({
        'export': {
          'optional': null,
          'pages': [2, 1],
          'format': 'pdf',
        },
      });
      expect(store.commitCount, before + 2);
      expect(notifications, 2);
    },
  );

  test(
    'failed preference save remains retryable and snapshots caller input',
    () async {
      final store = MemoryKeyValueStore();
      final repo = await LibraryRepository.open(store: store);
      addTearDown(repo.close);
      final values = <dynamic>[1, 2];
      store.failNextCommit = true;
      final failed = repo.saveSettings({'values': values});
      values.add(3);
      await expectLater(failed, throwsStateError);
      expect(repo.settings.containsKey('values'), isFalse);
      await repo.saveSettings({
        'values': [1, 2],
      });
      expect(repo.settings['values'], [1, 2]);
    },
  );

  testWidgets('dialog restores choices but uses the current note title', (
    tester,
  ) async {
    ExportRequest? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                await showExportDialog(
                  context,
                  Notebook.blank(title: 'Current note'),
                  0,
                  prepare: (request) async {
                    result = request;
                    return null;
                  },
                  preferences: const ExportPreferences(
                    options: ExportOptions(format: ExportFormat.png, scale: 3),
                  ),
                );
              },
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text('Current note'), findsOneWidget);
    await tester.tap(find.text('保存文件'));
    await tester.pumpAndSettle();
    expect(result!.filename, 'Current note');
    expect(result!.options.format, ExportFormat.png);
    expect(result!.options.scale, 3);
    expect(result!.share, isFalse);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    result = null;
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(result, isNull);
  });

  testWidgets('restored custom range cannot silently export the whole note', (
    tester,
  ) async {
    ExportRequest? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                await showExportDialog(
                  context,
                  Notebook.blank(title: 'Current note'),
                  0,
                  prepare: (request) async {
                    result = request;
                    return null;
                  },
                  preferences: const ExportPreferences(range: 'range'),
                );
              },
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存文件'));
    await tester.pumpAndSettle();
    expect(result, isNull);
    expect(find.byType(NoteDialog), findsOneWidget);
    expect(find.textContaining('请输入页码。'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
  });

  test('fresh export preferences use PDF and do not store delivery action', () {
    final saved = ExportPreferences.fromJson(null);
    expect(saved.toJson().containsKey('share'), isFalse);
    expect(saved.range, 'all');
    expect(saved.options.format, ExportFormat.pdf);
  });

  test('export preferences round trip without document-specific fields', () {
    const original = ExportPreferences(
      range: 'range',
      options: ExportOptions(
        format: ExportFormat.jpg,
        pageIndices: [3, 7],
        scale: 3,
        quality: 75,
        includeBackground: false,
        watermark: true,
        watermarkText: 'DongLan',
        watermarkSize: 20,
        watermarkMargin: 24,
        watermarkOpacity: .6,
      ),
    );
    final restored = ExportPreferences.fromJson(original.toJson());
    expect(restored.toJson(), original.toJson());
    expect(restored.options.pageIndices, isEmpty);
    expect(original.toJson().containsKey('filename'), isFalse);
    expect(original.toJson().containsKey('pageIndices'), isFalse);
  });

  test('invalid stored values fall back to safe widget ranges', () {
    final saved = ExportPreferences.fromJson({
      'format': 'invalid',
      'range': 0,
      'share': 'false',
      'scale': 2.5,
      'quality': double.infinity,
      'opacity': double.nan,
      'size': -1,
      'margin': 100,
      'watermarkText': false,
    });
    expect(saved.toJson(), const ExportPreferences().toJson());
    expect(
      ExportPreferences.fromJson('broken').toJson(),
      const ExportPreferences().toJson(),
    );
  });

  test(
    'saving export preferences preserves unrelated repository settings',
    () async {
      final store = MemoryKeyValueStore();
      final repo = await LibraryRepository.open(store: store);
      await repo.saveSettings({'theme': 'dark'});
      await repo.saveSettings({
        ExportPreferences.settingsKey: const ExportPreferences(range: 'current')
            .toJson(),
      });
      expect(repo.settings['theme'], 'dark');
      expect(
        ExportPreferences.fromJson(repo.settings[ExportPreferences.settingsKey])
            .range,
        'current',
      );
      final reopened = await LibraryRepository.open(store: store);
      expect(reopened.settings['theme'], 'dark');
      expect(
        ExportPreferences.fromJson(
          reopened.settings[ExportPreferences.settingsKey],
        ).range,
        'current',
      );
    },
  );
}
