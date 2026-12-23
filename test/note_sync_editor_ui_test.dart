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
        final beforeViewport = canvas.viewport.snapshot;
        final canvasState = tester.state<NoteCanvasState>(
          find.byType(NoteCanvas),
        );
        final viewCenter = canvasState.viewportSize.center(Offset.zero);
        final beforeAnchor = canvasState.screenToPage(viewCenter);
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
        expect(find.text('同步中…'), findsOneWidget);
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
              'artifacts/reports/verification/note-sync-editor/$tag-$stage.png',
            );
            await file.parent.create(recursive: true);
            await file.writeAsBytes(bytes);
            frame.dispose();
          });
        }

        await capture('applying');
        final editorFocus = tester
            .widgetList<Focus>(find.byType(Focus))
            .singleWhere(
              (focus) => focus.focusNode?.debugLabel == 'Editor shortcuts',
            )
            .focusNode!;
        editorFocus.requestFocus();
        await tester.pump();
        final blockedRevision = editor.committedRevision;
        editor.selectIds(['unsaved']);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.delete);
        FocusManager.instance.rootScope.requestScopeFocus();
        await tester.pump();
        expect(
          FocusManager.instance.primaryFocus,
          FocusManager.instance.rootScope,
        );
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.delete);
        final revisionWhileBlocked = editor.committedRevision;
        var closed = false;
        final closing = appCloseGuards.prepareToClose().then(
          (_) => closed = true,
        );
        await tester.pump(const Duration(milliseconds: 80));
        expect(closed, isFalse);
        final beforeObjects = editor.page.objects.length;
        await tester.dragFrom(Offset(width * .7, 480), const Offset(30, 50));
        expect(editor.page.objects.length, beforeObjects);
        release.complete();
        await tester.pumpAndSettle();
        await pending;
        for (var i = 0; i < 80 && !closed; i++) {
          await tester.pump(const Duration(milliseconds: 25));
        }
        expect(closed, isTrue);
        await closing;
        expect(revisionWhileBlocked, blockedRevision);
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
}
