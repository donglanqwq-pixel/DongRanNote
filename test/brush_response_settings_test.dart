import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:lightweight_notes/ui/settings_screen.dart' as base;
import 'package:lightweight_notes/platform/close_guard.dart';

class _DelayedStore extends MemoryKeyValueStore {
  Completer<void>? gate;
  int active = 0, maxActive = 0;
  @override
  Future<void> commit(
    Map<String, Uint8List> writes, {
    Set<String> deletes = const {},
  }) async {
    active++;
    if (active > maxActive) maxActive = active;
    try {
      await gate?.future;
      await super.commit(writes, deletes: deletes);
    } finally {
      active--;
    }
  }
}

void main() {
  Future<ValueChanged<bool>> switchCallback(
    WidgetTester tester,
    String label,
  ) async {
    await tester.scrollUntilVisible(
      find.text(label),
      180,
      scrollable: find
          .descendant(
            of: find.byType(base.SettingsScreen),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    return tester
        .widget<SwitchListTile>(
          find.ancestor(
            of: find.text(label),
            matching: find.byType(SwitchListTile),
          ),
        )
        .onChanged!;
  }

  test(
    'response updates merge with a queued pen edit, not an old snapshot',
    () async {
      final store = _DelayedStore();
      final repo = await LibraryRepository.open(store: store);
      addTearDown(repo.close);
      store.gate = Completer<void>();
      final first = repo.saveSettings({
        'currentBrush': {'width': 8.5, 'color': 0xffb13349},
      });
      final response = repo.saveBrushResponse({'pressureEnabled': false});
      store.gate!.complete();
      await Future.wait([first, response]);
      expect(repo.settings['currentBrush'], {
        'width': 8.5,
        'color': 0xffb13349,
        'pressureEnabled': false,
      });
    },
  );

  testWidgets(
    'rapid response edits coalesce while a durable commit is delayed',
    (tester) async {
      final store = _DelayedStore();
      final repo = await LibraryRepository.open(store: store);
      await tester.pumpWidget(
        MaterialApp(home: base.SettingsScreen(repository: repo)),
      );
      await tester.pumpAndSettle();
      final pressure = await switchCallback(tester, '压感');
      final speed = await switchCallback(tester, '速度变化');
      final tilt = await switchCallback(tester, '倾角与侧锋');
      store.gate = Completer<void>();
      pressure(false);
      await tester.pump(const Duration(milliseconds: 200));
      expect(store.active, 1);
      speed(false);
      tilt(false);
      await tester.pump(const Duration(milliseconds: 200));
      expect(store.maxActive, 1);
      store.gate!.complete();
      await tester.pumpAndSettle();
      final saved = repo.settings['currentBrush'] as Map;
      for (final key in ['pressureEnabled', 'speedEnabled', 'tiltEnabled']) {
        expect(saved[key], false);
      }
      expect(appCloseGuards.hasPendingChanges, false);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await repo.close();
    },
  );

  testWidgets(
    'failed response writes survive close and retry without losing switches',
    (tester) async {
      final store = MemoryKeyValueStore();
      final repo = await LibraryRepository.open(store: store);
      var closed = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: base.SettingsScreen(repository: repo, onClose: () => closed++),
        ),
      );
      await tester.pumpAndSettle();
      final pressure = await switchCallback(tester, '压感');
      store.failNextCommit = true;
      pressure(false);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      expect(appCloseGuards.hasPendingChanges, true);
      expect(find.text('笔触设置未保存'), findsOneWidget);
      store.failNextCommit = true;
      await tester.tap(find.byTooltip('关闭设置'));
      await tester.pumpAndSettle();
      expect(closed, 0);
      expect(appCloseGuards.hasPendingChanges, true);
      await tester.ensureVisible(find.text('重试'));
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect((repo.settings['currentBrush'] as Map)['pressureEnabled'], false);
      expect(appCloseGuards.hasPendingChanges, false);
      await tester.tap(find.byTooltip('关闭设置'));
      await tester.pumpAndSettle();
      expect(closed, 1);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await repo.close();
    },
  );

  testWidgets(
    'settings edit the current preset without replacing other fields',
    (tester) async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      await repo.saveSettings({
        'currentBrush': {
          'kind': 'pencil',
          'color': 0xfff0486e,
          'width': 7.0,
          'opacity': .4,
          'smoothing': .6,
          'pressureEnabled': true,
          'speedEnabled': true,
          'tiltEnabled': true,
        },
      });
      await repo.createNotebook('笔触响应验收');
      await tester.pumpWidget(NotesApp(repository: repo));
      await tester.pumpAndSettle();
      await tester.tap(find.text('笔触响应验收'));
      await tester.pumpAndSettle();
      final state = tester.state(find.byType(EditorScreen)) as dynamic;
      await state.openSettings();
      await tester.pumpAndSettle();
      for (final label in ['压感', '速度变化', '倾角与侧锋']) {
        await tester.scrollUntilVisible(
          find.text(label),
          200,
          scrollable: find
              .descendant(
                of: find.byType(base.SettingsScreen),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.ensureVisible(find.text(label));
        await tester.pumpAndSettle();
        await tester.tap(find.text(label));
        await tester.pump();
        final active = tester.widget<NoteCanvas>(find.byType(NoteCanvas)).brush;
        expect(switch (label) {
          '压感' => active.pressureEnabled,
          '速度变化' => active.speedEnabled,
          _ => active.tiltEnabled,
        }, false);
        await tester.pumpAndSettle();
      }
      final saved = repo.settings['currentBrush'] as Map;
      expect(saved['pressureEnabled'], false);
      expect(saved['speedEnabled'], false);
      expect(saved['tiltEnabled'], false);
      expect(saved['color'], 0xfff0486e);
      expect(saved['width'], 7.0);
      expect(saved['opacity'], .4);
      expect(saved['smoothing'], .6);
      final brush = tester.widget<NoteCanvas>(find.byType(NoteCanvas)).brush;
      expect(brush.pressureEnabled, false);
      expect(brush.speedEnabled, false);
      expect(brush.tiltEnabled, false);
      expect(brush.width, 7);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await repo.close();
      expect(tester.takeException(), isNull);
    },
  );
}
