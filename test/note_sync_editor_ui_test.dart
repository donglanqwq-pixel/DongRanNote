import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/note_sync_commit.dart';
import 'package:lightweight_notes/data/note_sync_editor_guard.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/platform/close_guard.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

import 'support/font_fixtures.dart';

void main() {
  setUpAll(() async {
    for (final family in ['NotoSansSC', 'sans-serif']) {
      await (FontLoader(family)
            ..addFont(loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf')))
          .load();
    }
    await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
          loadFontFixture('packages/lucide_icons_flutter/assets/lucide.ttf'),
        ))
        .load();
  });
  testWidgets('library opens B while background sync of A remains admitted', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1180, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final store = MemoryKeyValueStore();
    final repo = await LibraryRepository.open(store: store);
    for (final id in ['a', 'b']) {
      await repo.saveNotebook(
        Notebook(
          id: id,
          title: '隔离笔记 $id',
          pages: [
            NotePage(
              id: '$id-original-page',
              objects: [
                NoteObject(
                  id: '$id-original-text',
                  type: ObjectType.text,
                  text: '$id 的原页内容',
                  position: const Offset(70, 120),
                  fontSize: 24,
                ),
              ],
            ),
          ],
        ),
      );
    }
    await tester.pumpWidget(NotesApp(repository: repo));
    await tester.pumpAndSettle();
    final entered = Completer<void>(), release = Completer<void>();
    final pending = NoteSyncEditorGuard.forRepository(repo)
        .withSavedEditor('a', () async {
          entered.complete();
          await release.future;
        });
    await tester.pump();
    expect(entered.isCompleted, isTrue);
    try {
      await tester.tap(find.text('隔离笔记 b'));
      // Keep A blocked for the entire open, write, return and reopen path.
      // A bounded pump makes the old global wait fail without releasing A.
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 25));
      }
      expect(find.byType(NoteCanvas), findsOneWidget);
      final editor = tester.widget<NoteCanvas>(find.byType(NoteCanvas)).editor;
      expect(editor.notebook.id, 'b');
      expect(editor.page.id, 'b-original-page');
      expect(editor.page.objects.single.text, 'b 的原页内容');
      final stroke = await tester.startGesture(
        const Offset(800, 480),
        kind: ui.PointerDeviceKind.stylus,
      );
      await stroke.moveBy(const Offset(30, 20));
      await stroke.up();
      await tester.pumpAndSettle();
      final inkId = editor.page.objects
          .singleWhere((object) => object.type == ObjectType.ink)
          .id;
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(NoteCanvas), findsNothing);
      expect(release.isCompleted, isFalse);
      await tester.tap(find.text('隔离笔记 b'));
      await tester.pumpAndSettle();
      final reopened = tester
          .widget<NoteCanvas>(find.byType(NoteCanvas))
          .editor;
      expect(reopened.notebook.id, 'b');
      expect(reopened.page.id, 'b-original-page');
      expect(
        reopened.page.objects.map((object) => object.id),
        containsAll(['b-original-text', inkId]),
      );
      expect(
        repo.notebook('a')!.pages.single.objects.single.id,
        'a-original-text',
      );
      expect(release.isCompleted, isFalse);
      expect(tester.takeException(), isNull);
    } finally {
      release.complete();
      await tester.pumpAndSettle();
      await pending;
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await repo.close();
    }
  });

  for (final width in [1180.0, 390.0]) {
    for (final dark in [false, true]) {
      final tag = '${width.toInt()}-${dark ? 'dark' : 'light'}';
      testWidgets('saved editor barrier and remote reload $tag', (
        tester,
      ) async {
        tester.view.physicalSize = Size(width, 844);
        tester.view.devicePixelRatio = 1;
        tester.view.padding = const FakeViewPadding(
          top: 24,
          bottom: 20,
          left: 8,
          right: 8,
        );
        tester.platformDispatcher.textScaleFactorTestValue = 1.6;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final store = MemoryKeyValueStore();
        final repo = await LibraryRepository.open(store: store);
        await repo.saveSettings({'theme': dark ? 'dark' : 'light'});
        await repo.saveNotebook(
          Notebook(
            id: 'note',
            title: '同步验收',
            pages: [
              NotePage(
                id: 'page',
                objects: [
                  NoteObject(
                    id: 'original',
                    type: ObjectType.text,
                    text: '本地原稿',
                    position: const Offset(70, 120),
                    fontSize: 24,
                  ),
                ],
              ),
            ],
          ),
        );
        final boundary = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: NotesApp(repository: repo),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('同步验收'));
        await tester.pumpAndSettle();
        final canvas = tester.widget<NoteCanvas>(find.byType(NoteCanvas));
        final editor = canvas.editor;
        editor.addObject(
          NoteObject(
            id: 'unsaved',
            type: ObjectType.text,
            text: '尚未自动保存的编辑',
            position: const Offset(70, 180),
            width: 450,
            fontSize: 24,
          ),
        );
        expect(
          repo
              .notebook('note')!
              .pages
              .first
              .objects
              .any((o) => o.id == 'unsaved'),
          isFalse,
        );
        final canvasState = tester.state<NoteCanvasState>(
          find.byType(NoteCanvas),
        );
        final viewCenter = canvasState.viewportSize.center(Offset.zero);
        final reached = Completer<void>(), release = Completer<void>();
        var savedLocalAtApply = false;
        final pending = NoteSyncEditorGuard.forRepository(repo)
            .withSavedEditor('note', () async {
              final read = (await repo.readCommittedSyncNote(
                'note',
                shouldContinue: () => true,
              ))!;
              savedLocalAtApply = read.notebook.pages.first.objects.any(
                (o) => o.id == 'unsaved',
              );
              reached.complete();
              await release.future;
              final incoming = read.notebook.copyWith(
                title: '远端已应用',
                pages: [
                  if (tag == '1180-light') NotePage(id: 'inserted-before'),
                  read.notebook.pages.first.copyWith(
                    objects: [
                      ...read.notebook.pages.first.objects,
                      NoteObject(
                        id: 'remote',
                        type: ObjectType.text,
                        text: '接收到的修改',
                        position: const Offset(70, 240),
                        width: 400,
                        fontSize: 24,
                      ),
                    ],
                  ),
                  ...read.notebook.pages.skip(1),
                ],
              );
              final key = NoteSyncCommitKey(
                applicationId: 'note',
                spaceId: 'space',
                replicaId: 'receiver',
                businessEpoch: await repo.syncBusinessEpoch(),
                sourceReplicaId: 'sender',
                batchId: 'batch',
                contentDigest: Uint8List(32),
              );
              await repo.commitSyncApplication(
                noteId: 'note',
                result: NoteSyncCommitReceipt(
                  key: key,
                  receipt: Uint8List.fromList([1]),
                ),
                expectedRestoreEpoch: repo.restoreEpoch,
                localRead: read,
                snapshot: LibrarySnapshot(
                  notebooks: [incoming],
                  folders: const [],
                  settings: const {},
                  assets: const {},
                  assetBytes: const {},
                ),
                syncRecords: const {},
              );
            });
        for (var i = 0; i < 80 && !reached.isCompleted; i++) {
          await tester.pump(const Duration(milliseconds: 25));
        }
        expect(reached.isCompleted, isTrue);
        expect(savedLocalAtApply, isTrue);
        expect(find.text('同步中…'), findsNothing);
        Future<void> capture(String stage) async {
          await tester.pump(const Duration(milliseconds: 400));
          await tester.runAsync(() async {
            final frame =
                await (boundary.currentContext!.findRenderObject()
                        as RenderRepaintBoundary)
                    .toImage();
            final bytes = (await frame.toByteData(
              format: ui.ImageByteFormat.png,
            ))!.buffer.asUint8List();
            final file = File(
              'artifacts/reports/verification/note-sync-editor62/$tag-$stage.png',
            );
            await file.parent.create(recursive: true);
            await file.writeAsBytes(bytes);
            frame.dispose();
          });
        }

        await capture('applying');
        if (dark) {
          // Navigate while the incoming snapshot is being prepared. The
          // reload must retain the new viewport, not the one at sync start.
          final initialScale = canvas.viewport.scale;
          final center = tester.getCenter(find.byType(NoteCanvas));
          final left = await tester.startGesture(
            center - const Offset(60, 0),
            pointer: 31,
          );
          final right = await tester.startGesture(
            center + const Offset(60, 0),
            pointer: 32,
          );
          for (var i = 1; i <= 6; i++) {
            await left.moveBy(const Offset(-4, 3));
            await right.moveBy(const Offset(4, 3));
            await tester.pump(const Duration(milliseconds: 16));
          }
          await left.up();
          await right.up();
          await tester.pumpAndSettle();
          expect(canvas.viewport.scale, greaterThan(initialScale));
        }
        final beforeViewport = canvas.viewport.snapshot;
        final beforeAnchor = canvasState.screenToPage(viewCenter);
        final editorFocus = tester
            .widgetList<Focus>(find.byType(Focus))
            .singleWhere(
              (focus) => focus.focusNode?.debugLabel == 'Editor shortcuts',
            )
            .focusNode!;
        editorFocus.requestFocus();
        await tester.pump();
        var closed = false;
        final closing = appCloseGuards.prepareToClose().then(
          (_) => closed = true,
        );
        await tester.pump(const Duration(milliseconds: 80));
        expect(closed, isFalse);
        release.complete();
        await tester.pumpAndSettle();
        await pending;
        for (var i = 0; i < 80 && !closed; i++) {
          await tester.pump(const Duration(milliseconds: 25));
        }
        expect(closed, isTrue);
        await closing;
        await tester.pumpAndSettle();
        expect(find.text('同步中…'), findsNothing);
        expect(editor.notebook.title, '远端已应用');
        expect(editor.page.id, 'page');
        expect(
          editor.page.objects.map((o) => o.id),
          containsAll(['original', 'unsaved', 'remote']),
        );
        expect(editor.canUndo, isFalse);
        expect(canvas.viewport.scale, beforeViewport.scale);
        expect(canvas.viewport.rotation, beforeViewport.rotation);
        expect(
          (canvasState.screenToPage(viewCenter) - beforeAnchor).distance,
          lessThan(.001),
        );
        await capture('applied');
        editorFocus.requestFocus();
        await tester.pump();
        editor.selectIds(['remote']);
        await tester.sendKeyEvent(LogicalKeyboardKey.delete);
        expect(editor.page.objects.any((o) => o.id == 'remote'), isFalse);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        expect(editor.page.objects.any((o) => o.id == 'remote'), isTrue);
        if (tag == '1180-light') {
          const files = MethodChannel('lightweight_notes/files');
          final clipboard = Completer<Object?>();
          var clipboardRequested = false;
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            files,
            (call) async {
              if (call.method == 'clipboardContent') {
                clipboardRequested = true;
                return clipboard.future;
              }
              return call.method == 'clipboardRevision'
                  ? 'system:sync-test'
                  : null;
            },
          );
          addTearDown(
            () => tester.binding.defaultBinaryMessenger
                .setMockMethodCallHandler(files, null),
          );
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
          await tester.pump();
          expect(clipboardRequested, isTrue);
          await expectLater(
            NoteSyncEditorGuard.forRepository(repo).withSavedEditor(
              'note',
              () async =>
                  fail('a pending editor command still owns its result'),
            ),
            throwsA(isA<NoteSyncEditorBusyException>()),
          );
          clipboard.complete({
            'text': '在途粘贴已完成',
            'revision': 'system:sync-test',
          });
          await tester.pumpAndSettle();
          expect(editor.page.objects.any((o) => o.text == '在途粘贴已完成'), isTrue);
          editor.addObject(
            NoteObject(
              id: 'save-failure',
              type: ObjectType.text,
              text: '保存失败后保留',
            ),
          );
          store.failNextCommit = true;
          Object? failure;
          var appliedAfterFailedSave = false;
          final failed = NoteSyncEditorGuard.forRepository(repo)
              .withSavedEditor('note', () async {
                appliedAfterFailedSave = true;
              })
              .then<void>(
                (_) {},
                onError: (Object error) {
                  failure = error;
                },
              );
          await tester.pumpAndSettle();
          await failed;
          expect(failure, isNotNull);
          expect(appliedAfterFailedSave, isFalse);
          expect(
            editor.page.objects.any((o) => o.id == 'save-failure'),
            isTrue,
          );
          await tester.tap(find.text('重试保存'));
          await tester.pumpAndSettle();
          final retry = NoteSyncEditorGuard.forRepository(repo)
              .withSavedEditor('note', () async {});
          await tester.pumpAndSettle();
          await retry;
          expect(
            editor.canUndo,
            isTrue,
            reason: 'No content change must keep local undo',
          );
          final stroke = await tester.startGesture(
            const Offset(800, 480),
            kind: ui.PointerDeviceKind.stylus,
          );
          await stroke.moveBy(const Offset(20, 30));
          await tester.pump();
          var appliedDuringStroke = false;
          await expectLater(
            NoteSyncEditorGuard.forRepository(
              repo,
            ).withSavedEditor('note', () async => appliedDuringStroke = true),
            throwsA(isA<NoteSyncEditorBusyException>()),
          );
          expect(appliedDuringStroke, isFalse);
          await stroke.up();
          await tester.pumpAndSettle();
          final deletion = NoteSyncEditorGuard.forRepository(repo)
              .withSavedEditor('note', () async {
                final read = (await repo.readCommittedSyncNote(
                  'note',
                  shouldContinue: () => true,
                ))!;
                await repo.commitSyncApplication(
                  noteId: 'note',
                  result: NoteSyncCommitReceipt(
                    key: NoteSyncCommitKey(
                      applicationId: 'note',
                      spaceId: 'space',
                      replicaId: 'receiver',
                      businessEpoch: await repo.syncBusinessEpoch(),
                      sourceReplicaId: 'sender',
                      batchId: 'delete',
                      contentDigest: Uint8List(32),
                    ),
                    receipt: Uint8List.fromList([2]),
                  ),
                  expectedRestoreEpoch: repo.restoreEpoch,
                  localRead: read,
                  deleteNote: true,
                  syncRecords: const {},
                );
              });
          await tester.pumpAndSettle();
          await deletion;
          await tester.pumpAndSettle();
          expect(find.byType(NoteCanvas), findsNothing);
          expect(repo.catalogEntry('note'), isNull);
          await capture('deleted');
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        await repo.close();
      });
    }
  }
  for (final deleteNote in [false, true]) {
    testWidgets(
      'preparing sync preserves live stylus input delete=$deleteNote',
      (tester) async {
        tester.view.physicalSize = const Size(1180, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final store = MemoryKeyValueStore();
        final repo = await LibraryRepository.open(store: store);
        await repo.saveNotebook(
          Notebook(
            id: 'note',
            title: '同步竞争',
            pages: [NotePage(id: 'page')],
          ),
        );
        await tester.pumpWidget(NotesApp(repository: repo));
        await tester.pumpAndSettle();
        await tester.tap(find.text('同步竞争'));
        await tester.pumpAndSettle();
        final editor = tester
            .widget<NoteCanvas>(find.byType(NoteCanvas))
            .editor;
        final reached = Completer<void>(), release = Completer<void>();
        final key = NoteSyncCommitKey(
          applicationId: 'note',
          spaceId: 'space',
          replicaId: 'receiver',
          businessEpoch: await repo.syncBusinessEpoch(),
          sourceReplicaId: 'sender',
          batchId: 'race-$deleteNote',
          contentDigest: Uint8List(32),
        );
        Object? failure;
        var attemptedCommit = false;
        final pending = NoteSyncEditorGuard.forRepository(repo)
            .withSavedEditor('note', () async {
              final read = (await repo.readCommittedSyncNote(
                'note',
                shouldContinue: () => true,
              ))!;
              reached.complete();
              await release.future;
              attemptedCommit = true;
              await repo.commitSyncApplication(
                noteId: 'note',
                result: NoteSyncCommitReceipt(
                  key: key,
                  receipt: Uint8List.fromList([3]),
                ),
                expectedRestoreEpoch: repo.restoreEpoch,
                localRead: read,
                deleteNote: deleteNote,
                snapshot: deleteNote
                    ? null
                    : LibrarySnapshot(
                        notebooks: [read.notebook],
                        folders: const [],
                        settings: const {},
                        assets: const {},
                        assetBytes: const {},
                      ),
                syncRecords: const {},
              );
            })
            .then<void>((_) {}, onError: (Object error) => failure = error);
        for (var i = 0; i < 80 && !reached.isCompleted; i++) {
          await tester.pump(const Duration(milliseconds: 25));
        }
        expect(reached.isCompleted, isTrue);
        expect(find.text('同步中…'), findsNothing);
        final firstStroke = await tester.startGesture(
          const Offset(740, 440),
          kind: ui.PointerDeviceKind.stylus,
        );
        await firstStroke.moveBy(const Offset(30, 20));
        await firstStroke.up();
        await tester.pumpAndSettle();
        expect(
          editor.page.objects.where((o) => o.type == ObjectType.ink),
          hasLength(1),
        );
        final firstStrokeId = editor.page.objects.single.id;
        final editorFocus = tester
            .widgetList<Focus>(find.byType(Focus))
            .singleWhere(
              (focus) => focus.focusNode?.debugLabel == 'Editor shortcuts',
            )
            .focusNode!;
        editorFocus.requestFocus();
        await tester.pump();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        expect(editor.page.objects.any((o) => o.id == firstStrokeId), isFalse);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        expect(editor.page.objects.any((o) => o.id == firstStrokeId), isTrue);
        final stroke = await tester.startGesture(
          const Offset(800, 480),
          kind: ui.PointerDeviceKind.stylus,
        );
        await stroke.moveBy(const Offset(20, 30));
        await tester.pump();
        release.complete();
        await tester.pumpAndSettle();
        await pending;
        expect(attemptedCommit, isTrue);
        expect(
          failure,
          anyOf(
            isA<NoteSyncEditorBusyException>(),
            isA<StoreConflictException>(),
          ),
        );
        expect(await repo.lookupSyncApplication(key), isNull);
        expect(repo.catalogEntry('note'), isNotNull);
        await stroke.moveBy(const Offset(20, -10));
        await stroke.up();
        await tester.pumpAndSettle();
        final ink = editor.page.objects
            .where((o) => o.type == ObjectType.ink)
            .toList();
        expect(ink, hasLength(2));
        final strokeIds = ink.map((o) => o.id).toSet();
        expect(strokeIds, contains(firstStrokeId));
        final saving = NoteSyncEditorGuard.forRepository(repo)
            .withSavedEditor('note', () async {});
        await tester.pumpAndSettle();
        await saving;
        expect(await repo.lookupSyncApplication(key), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        await repo.close();
        final reopened = await LibraryRepository.open(store: store);
        final persisted = await reopened.loadNotebook('note');
        expect(
          persisted.pages.first.objects.map((o) => o.id),
          containsAll(strokeIds),
        );
        expect(
          persisted.pages.first.objects.where((o) => o.type == ObjectType.ink),
          hasLength(2),
        );
        expect(await reopened.lookupSyncApplication(key), isNull);
        await reopened.close();
        expect(tester.takeException(), isNull);
      },
    );
  }
}
