import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/note_sync_message.dart';
import 'package:lightweight_notes/data/note_sync_projection.dart';
import 'package:lightweight_notes/data/note_sync_revision.dart';
import 'package:lightweight_notes/platform/note_sync_controller.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/note_merge_paper.dart';
import 'package:lightweight_notes/ui/note_merge_dialog.dart';
import 'package:lightweight_notes/data/note_sync_merge.dart';
import 'package:lightweight_notes/ui/note_sync_panel.dart';

import 'note_sync_dialog_test.dart' show FakeSyncController;
import 'support/font_fixtures.dart';

NoteSyncProjection _projection(String text) => NoteSyncProjection.fromSnapshot(
  LibrarySnapshot(
    notebooks: [
      Notebook(
        id: 'merge-note',
        title: '课堂手记',
        createdAt: DateTime.utc(2026, 12, 20),
        updatedAt: DateTime.utc(2026, 12, 20),
        pages: [
          NotePage(
            id: 'page',
            width: 400,
            height: 560,
            objects: [
              NoteObject(
                id: 'text',
                type: ObjectType.text,
                text: text,
                position: const Offset(36, 48),
                width: 300,
                height: 80,
              ),
            ],
          ),
        ],
      ),
    ],
    folders: [],
    settings: {},
    assets: {},
    assetBytes: {},
  ),
);

NoteSyncProjection _inkBranch(bool local) {
  final body = _projection('01  函数、数列极限与连续性').toSnapshot();
  final note = body.notebooks.single;
  final page = note.pages.single;
  return NoteSyncProjection.fromSnapshot(
    LibrarySnapshot(
      notebooks: [
        note.copyWith(
          pages: [
            page.copyWith(
              objects: [
                page.objects.single.copyWith(
                  bold: true,
                  position: const Offset(22, 22),
                  width: 360,
                  fontSize: 18,
                ),
                for (var i = 0; i < 4; i++)
                  NoteObject(
                    id: 'q$i',
                    type: ObjectType.text,
                    text: [
                      '1.  判断下列函数的奇偶性。',
                      '2.  证明数列的极限存在。',
                      '3.  在原点处连续吗？',
                      '4.  讨论函数的定义域。',
                    ][i],
                    position: Offset(24, 76.0 + 116 * i),
                    fontSize: 15,
                    width: 354,
                    height: 32,
                  ),
                for (var i = local ? 0 : 12; i < (local ? 12 : 22); i++)
                  NoteObject(
                    id: 'pen$i',
                    type: ObjectType.ink,
                    position: Offset(
                      35.0 + 52 * (i % 6),
                      115.0 + (i ~/ 6) * 116,
                    ),
                    strokeWidth: 2.3,
                    width: 42,
                    height: 40,
                    color: 0xff2852a3,
                    points: const [
                      InkPoint(0, 12),
                      InkPoint(6, 23),
                      InkPoint(10, 25),
                      InkPoint(17, 16),
                      InkPoint(23, 5),
                      InkPoint(33, 9),
                    ],
                  ),
              ],
            ),
            NotePage(id: 'context', width: 400, height: 560),
          ],
        ),
      ],
      folders: [],
      settings: {},
      assets: {},
      assetBytes: {},
    ),
  );
}

class _MergeController extends FakeSyncController {
  _MergeController(this.local, this.rows) {
    registered = true;
    conflictCount = rows.length;
    devices = [];
  }

  final NoteSyncProjection local;
  final List<NoteSyncConflict> rows;
  final commits = <NoteSyncProjection>[];
  final committedIds = <String>[];

  @override
  Future<List<NoteSyncConflict>> listConflicts() async => List.of(rows);

  @override
  Future<NoteSyncProjection> readMergeLocal(NoteSyncConflict conflict) async =>
      local;

  @override
  Future<void> commitMerge(
    NoteSyncConflict conflict, {
    required NoteSyncProjection expectedLocal,
    required NoteSyncProjection merged,
  }) async {
    expect(expectedLocal, same(local));
    commits.add(merged);
    committedIds.add(conflict.id);
    rows.removeWhere((row) => row.id == conflict.id);
    conflictCount = rows.length;
    notifyListeners();
  }
}

void main() {
  for (final phone in [false, true]) {
    for (final brightness in Brightness.values) {
      final label = '${phone ? 'phone-large' : 'desktop'}-${brightness.name}';
      testWidgets(
        'merge flow $label previews, cancels, and confirms each choice',
        (tester) async {
          tester.view.physicalSize = phone
              ? const Size(390, 844)
              : const Size(1120, 900);
          tester.view.devicePixelRatio = 1;
          tester.view.padding = const FakeViewPadding(
            top: 30,
            bottom: 24,
            left: 8,
            right: 8,
          );
          tester.platformDispatcher.textScaleFactorTestValue = phone ? 1.5 : 1;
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
          final repo = await LibraryRepository.open(
            store: MemoryKeyValueStore(),
          );
          addTearDown(repo.dispose);
          final local = _projection('本机课堂补记');
          await repo.saveNotebook(local.toSnapshot().notebooks.single);
          final revisions = <String, String>{};
          var version = 0;
          for (final name in ['base', 'remote']) {
            final projection = _projection(
              name == 'base' ? '原始课堂记录' : '对方课堂补记',
            );
            final revision = NoteSyncRevision.fromMessage(
              NoteSyncMessage.snapshot(
                projection: projection,
                revisionId: name,
                version: {'peer': ++version},
              ),
              projection: projection,
            );
            await repo.saveSyncRevision(
              update: NoteSyncRevisionUpdate(
                revision: revision,
                expectedHead: null,
                selectHead: false,
              ),
              expectedBusinessEpoch: await repo.syncBusinessEpoch(),
              expectedRestoreEpoch: repo.restoreEpoch,
              localRead: await repo.readCommittedSyncNote(
                'merge-note',
                shouldContinue: () => true,
              ),
            );
            revisions[name] = revision.contentId;
          }
          final controller = _MergeController(local, [
            for (var i = 0; i < 3; i++)
              NoteSyncConflict(
                id: 'conflict-$i',
                objectId: 'notebook/merge-note',
                type: 'note-structured',
                localRevision: 'local',
                remoteRevision: revisions['remote']!,
                baseRevision: revisions['base'],
                sourceDevice: 'peer-$i',
                timestampMillis: DateTime(
                  2026,
                  12,
                  20,
                  10,
                  i,
                ).millisecondsSinceEpoch,
              ),
          ]);
          final boundary = GlobalKey();
          await tester.pumpWidget(
            RepaintBoundary(
              key: boundary,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: buildNoteTheme(brightness),
                home: Builder(
                  builder: (context) => Scaffold(
                    body: TextButton(
                      onPressed: () => showNoteSyncPanel(
                        context,
                        controller,
                        repository: repo,
                      ),
                      child: const Text('打开同步'),
                    ),
                  ),
                ),
              ),
            ),
          );
          Future<void> capture(String state) async {
            expect(tester.takeException(), isNull);
            await tester.runAsync(() async {
              final rendered =
                  await (boundary.currentContext!.findRenderObject()!
                          as RenderRepaintBoundary)
                      .toImage(pixelRatio: 1);
              try {
                final png = await rendered.toByteData(
                  format: ui.ImageByteFormat.png,
                );
                final bitmap = image.decodePng(png!.buffer.asUint8List())!;
                final file = File(
                  'artifacts/reports/verification/merge-flow/$label-$state.jpg',
                );
                await file.parent.create(recursive: true);
                await file.writeAsBytes(image.encodeJpg(bitmap, quality: 92));
              } finally {
                rendered.dispose();
              }
            });
          }

          // The underlying sync indicator animates throughout the preview.
          Future<void> finishTransition() async {
            for (var frame = 0; frame < 10; frame++) {
              await tester.pump(const Duration(milliseconds: 100));
            }
          }

          Future<void> tap(String text) async {
            final target = find.text(text).last;
            await tester.ensureVisible(target);
            await finishTransition();
            await tester.tap(target);
            await tester.runAsync(() async {
              await Future<void>.delayed(const Duration(milliseconds: 250));
            });
            await finishTransition();
            expect(tester.takeException(), isNull);
          }

          await tap('打开同步');
          expect(find.text('课堂手记'), findsOneWidget);
          expect(find.textContaining('3 个版本'), findsOneWidget);
          expect(
            find.byKey(const ValueKey('notebook/merge-note')),
            findsOneWidget,
          );
          await tester.ensureVisible(find.text('课堂手记'));
          for (var frame = 0; frame < 10; frame++) {
            await tester.pump(const Duration(milliseconds: 100));
          }
          await capture('grouped');
          await tap('处理');
          expect(find.text('合并 · 课堂手记'), findsOneWidget);
          expect(find.byType(NoteMergePaper), findsOneWidget);
          await capture('page');
          await tap('文字 1');
          expect(find.text('本机：本机课堂补记'), findsOneWidget);
          expect(find.text('对方：对方课堂补记'), findsOneWidget);
          for (final side in ['本机', '对方']) {
            await tap(side);
            final paper = tester.widget<NoteMergePaper>(
              find.byType(NoteMergePaper),
            );
            expect(paper.page.objects.single.text, '$side课堂补记');
            expect(paper.selectedKey, 'object/text');
            expect(paper.regions.keys, contains('object/text'));
            final view = find.byKey(const ValueKey('merge-paper-viewer'));
            final viewer = tester.widget<InteractiveViewer>(view);
            final scale = viewer.transformationController!.value
                .getMaxScaleOnAxis();
            final center = tester.getCenter(view);
            final a = await tester.startGesture(
              center - const Offset(18, 0),
              pointer: 61,
            );
            final b = await tester.startGesture(
              center + const Offset(18, 0),
              pointer: 62,
            );
            await a.moveBy(const Offset(-20, 0));
            await tester.pump();
            await b.moveBy(const Offset(20, 0));
            await tester.pump();
            await a.moveBy(const Offset(-44, 0));
            await b.moveBy(const Offset(44, 0));
            await tester.pump();
            await a.up();
            await b.up();
            await finishTransition();
            expect(
              viewer.transformationController!.value.getMaxScaleOnAxis(),
              greaterThan(scale),
            );
            if (side == '本机') await capture('zoom');
          }
          await tap('保留本机');
          await tester.tap(find.byTooltip('取消'));
          await finishTransition();
          expect(controller.commits, isEmpty);
          expect(controller.conflictCount, 3);
          expect(
            (await repo.loadNotebook('merge-note'))
                .pages
                .single
                .objects
                .single
                .text,
            '本机课堂补记',
          );
          final choices = ['保留本机', '保留对方', '两版都留'];
          for (var i = 0; i < choices.length; i++) {
            await tap('处理');
            expect(find.text('确认合并'), findsNothing);
            await tap('文字 1');
            await tap(choices[i]);
            expect(controller.commits, hasLength(i));
            await capture('choice-$i');
            if (i == 2) {
              await tap('合并后');
              await tester.tap(find.byTooltip('下一页'));
              await finishTransition();
              expect(
                tester
                    .widget<NoteMergePaper>(find.byType(NoteMergePaper))
                    .page
                    .objects
                    .single
                    .text,
                '对方课堂补记',
              );
            }
            await tap('确认合并');
            expect(controller.commits, hasLength(i + 1));
            final pages = controller.commits.last
                .toSnapshot()
                .notebooks
                .single
                .pages;
            expect(pages, hasLength(i == 2 ? 2 : 1));
            expect(
              pages.first.objects.single.text,
              i == 1 ? '对方课堂补记' : '本机课堂补记',
            );
            if (i == 2) expect(pages.last.objects.single.text, '对方课堂补记');
          }
          expect(controller.committedIds, [
            'conflict-2',
            'conflict-1',
            'conflict-0',
          ]);
          expect(controller.conflictCount, 0);
          await tester.tap(find.byKey(const ValueKey('note-sync-back')));
          await tester.pumpAndSettle();
          final plan = NoteMergePlan(
            local: _inkBranch(true),
            remote: _inkBranch(false),
            base: null,
          );
          Future<NoteSyncProjection?> openReview() => showNoteMergeDialog(
            tester.element(find.text('打开同步')),
            repository: repo,
            title: '函数、数列极限与连续性 · 题目',
            plan: plan,
          );
          final review = openReview();
          await finishTransition();
          expect(find.text('待处理 22'), findsOneWidget);
          expect(find.text('已删除'), findsNothing);
          final paper = find.byType(NoteMergePaper);
          expect(tester.widget<NoteMergePaper>(paper).regions, hasLength(12));
          await capture('ink');
          await tester.tap(find.byTooltip('下一页'));
          await finishTransition();
          expect(tester.widget<NoteMergePaper>(paper).page.id, 'context');
          await tester.tap(find.byTooltip('上一页'));
          await finishTransition();
          final matrix = tester
              .widget<InteractiveViewer>(
                find.byKey(const ValueKey('merge-paper-viewer')),
              )
              .transformationController!
              .value;
          final hit =
              tester.getTopLeft(paper) +
              MatrixUtils.transformPoint(
                matrix,
                tester
                    .widget<NoteMergePaper>(paper)
                    .regions['object/pen0']!
                    .center,
              );
          await tester.tapAt(hit);
          await finishTransition();
          expect(
            tester.widget<NoteMergePaper>(paper).selectedKey,
            'object/pen0',
          );
          await capture('ink-item');
          await tap('保留本机');
          expect(find.text('待处理 21'), findsOneWidget);
          await tap('整页');
          await tap('合到一页');
          expect(
            tester.widget<NoteMergePaper>(paper).page.objects,
            hasLength(27),
          );
          await capture('ink-blend');
          await tap('确认合并');
          expect(
            (await review)!.toSnapshot().notebooks.single.pages.first.objects,
            hasLength(27),
          );
          final exact = openReview();
          await finishTransition();
          await tap('对方整页');
          expect(find.text('确认合并'), findsOneWidget);
          await tap('确认合并');
          expect(
            (await exact)!.toSnapshot().notebooks.single.pages.first.objects,
            hasLength(15),
          );
          // A note-level decision stays reachable when turning pages and
          // reviewing the merged result. It must not require another tap
          // on the same, single issue.
          final source = _inkBranch(true);
          final original = source.toSnapshot().notebooks.single;
          NoteSyncProjection branch(
            Notebook note, [
            List<NoteFolder> folders = const [],
          ]) => NoteSyncProjection.fromSnapshot(
            LibrarySnapshot(
              notebooks: [note],
              folders: folders,
              settings: {},
              assets: {},
              assetBytes: {},
            ),
          );
          final trashed = branch(
            original.copyWith(deletedAt: DateTime.utc(2026, 12, 21)),
          );
          final edited = branch(original.copyWith(title: '随堂补记'));
          Future<NoteSyncProjection?> decide(
            NoteSyncProjection here,
            NoteSyncProjection there,
          ) => showNoteMergeDialog(
            tester.element(find.text('打开同步')),
            repository: repo,
            title: original.title,
            plan: NoteMergePlan(local: here, remote: there, base: source),
          );
          final trashReview = decide(trashed, edited);
          await finishTransition();
          expect(find.text('本机已删除'), findsOneWidget);
          await capture('trash');
          await tester.tap(find.byTooltip('下一页'));
          await finishTransition();
          await tap('保留笔记');
          await tap('合并后');
          await tap('移入回收站');
          await tap('确认合并');
          final result = (await trashReview)!.toSnapshot().notebooks.single;
          expect(result.deletedAt, isNotNull);
          expect(result.title, '随堂补记');
          NoteSyncProjection moved(String id, String name) => branch(
            original.copyWith(folderId: id),
            [NoteFolder(id: id, name: name)],
          );
          final prefix = phone && brightness == Brightness.dark
              ? '二〇二六学年第一学期课堂笔记与复习资料期末总复习错题和历年试题整理'
              : '';
          final moveReview = decide(
            moved('math', '$prefix高数'),
            moved('english', '$prefix英语'),
          );
          await finishTransition();
          expect(find.text('本机：$prefix高数'), findsOneWidget);
          final otherPath = find.text('对方：$prefix英语');
          expect(tester.widget<Text>(otherPath).maxLines, isNull);
          await tester.ensureVisible(otherPath);
          await finishTransition();
          await capture('move');
          await tap('保留对方');
          await tap('确认合并');
          expect(
            (await moveReview)!.toSnapshot().notebooks.single.folderId,
            'english',
          );
          await tester.pumpWidget(const SizedBox.shrink());
          for (var frame = 0; frame < 10; frame++) {
            await tester.pump(const Duration(milliseconds: 100));
          }
        },
      );
    }
  }
}
