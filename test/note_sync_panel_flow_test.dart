import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/note_sync_projection.dart';
import 'package:lightweight_notes/platform/note_sync_controller.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/note_sync_panel.dart';

import 'note_sync_dialog_test.dart' show FakeSyncController;
import 'support/font_fixtures.dart';

const _first = NoteSyncDevice(
  deviceId: 'desktop-a10001',
  name: '书桌电脑',
  platform: 'windows',
  applicationId: 'note',
  installationId: 'installation-a10001',
);
const _second = NoteSyncDevice(
  deviceId: 'desktop-b20002',
  name: '书桌电脑',
  platform: 'windows',
  applicationId: 'note',
  installationId: 'installation-b20002',
);
const _last = NoteSyncDevice(
  deviceId: 'tablet-c30003',
  name: '随身平板',
  platform: 'android',
  applicationId: 'note',
  installationId: 'installation-c30003',
);

class _FlowSync extends FakeSyncController {
  @override
  String? aliasFor(NoteSyncDevice device) => switch (device.deviceId) {
    'desktop-a10001' => '书桌电脑 · 家里',
    'desktop-b20002' => '书桌电脑 · 学校',
    _ => null,
  };

  _FlowSync(String notebookId) {
    registered = true;
    devices = [_first, _second, _last];
    targets = [...devices];
    writableInstallations = devices.map((d) => d.installationId).toSet();
    pendingTargets = [
      for (final (index, target) in devices.indexed)
        NoteSyncPendingTarget(
          target: target,
          queuedCount: index + 1,
          queuedBatchIds: ['queued-$index'],
        ),
    ];
    pendingCount = 6;
    waitingSyncRelay = (session: Object(), token: 42);
    relayDestination = (target: _second, sequence: 128);
    conflictCount = 2;
    rows = [
      for (final (index, target) in [_first, _second].indexed)
        NoteSyncConflict(
          id: 'conflict-$index',
          objectId: 'notebook/$notebookId',
          type: 'note-structured',
          localRevision: 'local-$index',
          remoteRevision: 'remote-$index',
          baseRevision: 'base-$index',
          sourceDevice: target.deviceId,
          timestampMillis: DateTime(
            2026,
            12,
            21,
            10,
            index,
          ).millisecondsSinceEpoch,
        ),
    ];
  }

  late final List<NoteSyncConflict> rows;
  final openedConflicts = <String>[];
  @override
  int conflictSequence = 0;

  void replaceNewest(NoteSyncConflict conflict) {
    rows[1] = conflict;
    conflictSequence++;
    notifyListeners();
  }

  @override
  Future<List<NoteSyncConflict>> listConflicts() async => rows;

  // This fixture proves dispatch from the real button, not merge correctness.
  @override
  Future<NoteSyncProjection> readMergeLocal(NoteSyncConflict conflict) async {
    openedConflicts.add(conflict.id);
    throw StateError('交互夹具：已进入冲突处理');
  }
}

void main() {
  for (final (layout, size, scale) in [
    ('desktop', const Size(1120, 900), 1.0),
    ('narrow', const Size(320, 712), 1.6),
  ]) {
    for (final brightness in Brightness.values) {
      testWidgets('sync panel task return $layout ${brightness.name}', (
        tester,
      ) async {
        debugDefaultTargetPlatformOverride = layout == 'desktop'
            ? TargetPlatform.windows
            : TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        tester.view.padding = const FakeViewPadding(
          top: 30,
          bottom: 24,
          left: 8,
          right: 8,
        );
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPadding);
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
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        final notebook = await repo.createNotebook('线性代数课堂笔记');
        final sync = _FlowSync(notebook.id);
        final boundaryKey = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundaryKey,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildNoteTheme(brightness),
              home: Scaffold(
                body: SafeArea(
                  child: NoteSyncPanel(controller: sync, repository: repo),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        Future<void> capture(String state) async {
          expect(tester.takeException(), isNull);
          await tester.runAsync(() async {
            final boundary =
                boundaryKey.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary;
            final rendered = await boundary.toImage(pixelRatio: 1);
            try {
              final png = await rendered.toByteData(
                format: ui.ImageByteFormat.png,
              );
              final bitmap = image.decodePng(png!.buffer.asUint8List())!;
              final file = File(
                'artifacts/reports/verification/sync-panel-flow/$layout-${brightness.name}-$state.jpg',
              );
              await file.parent.create(recursive: true);
              await file.writeAsBytes(image.encodeJpg(bitmap, quality: 90));
            } finally {
              rendered.dispose();
            }
          });
        }

        final group = find.byKey(ValueKey('notebook/${notebook.id}'));
        final tasks = find.byKey(const ValueKey('note-sync-tasks'));
        final manage = find.byKey(ValueKey(('note-sync-manage', _last.route)));
        Finder process() => find
            .descendant(
              of: group,
              matching: find.widgetWithText(TextButton, '处理'),
            )
            .hitTestable();
        void checkTask() {
          expect(find.text('冲突 2').hitTestable(), findsWidgets);
          expect(process(), findsWidgets);
          final title = find.descendant(
            of: group,
            matching: find.text('线性代数课堂笔记'),
          );
          expect(title.hitTestable(), findsOneWidget);
          final bounds = tester.getRect(title);
          expect(bounds.left, greaterThanOrEqualTo(8));
          expect(bounds.right, lessThanOrEqualTo(size.width - 8));
          expect(bounds.top, greaterThanOrEqualTo(30));
          expect(bounds.bottom, lessThanOrEqualTo(size.height - 24));
          final source = find
              .descendant(of: group, matching: find.textContaining('书桌电脑'))
              .hitTestable();
          expect(source, findsWidgets);
          // Same-name devices must remain distinguishable at the task itself.
          expect(
            find
                .descendant(
                  of: group,
                  matching: find.textContaining('书桌电脑 · 学校'),
                )
                .hitTestable(),
            findsWidgets,
          );
        }

        await capture('initial');
        checkTask();
        final firstCard = find.byKey(
          ValueKey(('note-sync-target', _first.route)),
        );
        final heading = tester.getRect(find.text('冲突 2'));
        if (layout == 'desktop') {
          expect(heading.right, lessThan(tester.getRect(firstCard).left));
          expect(heading.top, closeTo(tester.getRect(firstCard).top, 1));
        } else {
          final firstManage = find.byKey(
            ValueKey(('note-sync-manage', _first.route)),
          );
          expect(
            tester.getRect(group).bottom,
            lessThan(tester.getRect(firstCard).top),
          );
          expect(
            tester.getRect(firstManage).top,
            lessThan(tester.getRect(firstCard).top + 60),
          );
        }
        await tester.tap(
          find.descendant(of: group, matching: find.text('线性代数课堂笔记')),
        );
        await tester.pumpAndSettle();
        final earlier = find.byKey(const ValueKey('conflict-0'));
        expect(earlier, findsOneWidget);
        expect(
          find.descendant(
            of: earlier,
            matching: find.textContaining('书桌电脑 · 家里'),
          ),
          findsOneWidget,
        );
        expect(find.textContaining('a10001'), findsNothing);
        expect(find.textContaining('b20002'), findsNothing);

        await tester.ensureVisible(manage);
        await tester.pumpAndSettle();
        await tester.tap(manage);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 110));
        await capture('manage-motion-110ms');
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('移除设备').last);
        await tester.pumpAndSettle();
        await capture('manage-expanded');
        expect(find.text('移除设备').hitTestable(), findsOneWidget);
        expect(tasks.hitTestable(), findsOneWidget);
        await tester.tap(tasks);
        await tester.pumpAndSettle();
        await capture('task-return');
        checkTask();
        expect(
          find.byKey(const ValueKey(('process', 'conflict-1'))),
          findsOneWidget,
        );
        await tester.tap(process().first);
        await tester.pumpAndSettle();
        expect(sync.openedConflicts, ['conflict-1']);
        expect(find.textContaining('已进入冲突处理'), findsOneWidget);

        await tester.ensureVisible(manage);
        await tester.pumpAndSettle();
        expect(manage.hitTestable(), findsOneWidget);
        await tester.tap(manage);
        await tester.pumpAndSettle();
        await tester.tap(manage);
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('移除设备').last);
        await tester.pumpAndSettle();
        expect(find.text('移除设备').hitTestable(), findsOneWidget);
        expect(sync.approvedRelay, isNull);
        expect(sync.cancellations, isEmpty);
        expect(repo.catalogEntry(notebook.id)?.title, '线性代数课堂笔记');
        // One task resolved while a different conflict arrived: total unchanged.
        sync.replaceNewest(
          NoteSyncConflict(
            id: 'newer',
            objectId: 'notebook/${notebook.id}',
            type: 'note-structured',
            localRevision: 'new-local',
            remoteRevision: 'new-remote',
            sourceDevice: _last.deviceId,
            timestampMillis: sync.rows[1].timestampMillis + 1000,
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(tasks);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey(('process', 'conflict-1'))),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey(('process', 'newer'))).hitTestable(),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }
}
