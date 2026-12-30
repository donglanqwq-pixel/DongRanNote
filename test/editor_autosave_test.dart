import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/platform/close_guard.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:lightweight_notes/ui/settings_screen.dart' as settings;
// ignore: depend_on_referenced_packages
import 'package:share_plus_platform_interface/share_plus_platform_interface.dart';

class _ShareCapture extends SharePlatform {
  final calls = <ShareParams>[];
  @override
  Future<ShareResult> share(ShareParams params) async {
    calls.add(params);
    return const ShareResult('', ShareResultStatus.success);
  }
}

class _RestorePicker extends FilePicker {
  _RestorePicker(this.bytes);
  final Uint8List bytes;
  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = false,
    int compressionQuality = 0,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async => FilePickerResult([
    PlatformFile(name: 'restore.dlbackup', size: bytes.length, bytes: bytes),
  ]);
}

class _GateStore extends MemoryKeyValueStore {
  final gate = Completer<void>();
  bool tracking = false, blocked = false;
  int noteCommits = 0;

  @override
  Future<void> commit(
    Map<String, Uint8List> writes, {
    Set<String> deletes = const {},
  }) async {
    if (tracking && writes.keys.any((key) => key.startsWith('notebook/'))) {
      noteCommits++;
      if (noteCommits == 1) {
        blocked = true;
        await gate.future;
      }
    }
    await super.commit(writes, deletes: deletes);
  }
}

void main() {
  testWidgets(
    'backgrounding merges pending editor transactions into latest save',
    (tester) async {
      final store = _GateStore();
      final repo = await LibraryRepository.open(store: store);
      final note = await repo.createNotebook('后台合并');
      Future<void> lifecycle(AppLifecycleState state) async {
        // Use the platform channel so Flutter supplies hidden/inactive.
        await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          SystemChannels.lifecycle.name,
          SystemChannels.lifecycle.codec.encodeMessage(state.toString()),
          (_) {},
        );
      }
      try {
        await tester.pumpWidget(
          MaterialApp(
            home: EditorScreen(repository: repo, notebook: note),
          ),
        );
        await tester.pumpAndSettle();
        final canvas = tester.widget<NoteCanvas>(find.byType(NoteCanvas));
        store.tracking = true;
        for (var i = 0; i < 12; i++) {
          canvas.editor.addObject(
            NoteObject(id: 'edit-$i', type: ObjectType.text, text: 'edit $i'),
          );
          await tester.pump(const Duration(seconds: 1));
        }
        canvas.editor.undo();
        final pen = await tester.startGesture(
          tester.getCenter(find.byKey(const ValueKey('note-canvas'))),
          kind: ui.PointerDeviceKind.stylus,
        );
        await pen.moveBy(const Offset(30, 20));
        await pen.up();
        await tester.pumpAndSettle();
        final latestIds = canvas.editor.page.objects.map((o) => o.id).toList();
        expect(latestIds, hasLength(12));
        expect(canvas.editor.page.objects.last.type, ObjectType.ink);
        expect(store.noteCommits, 0);
        expect(repo.notebook(note.id)!.pages.first.objects, isEmpty);
        expect(appCloseGuards.hasPendingChanges, isTrue);

        await lifecycle(AppLifecycleState.paused);
        await tester.pump();
        expect(store.blocked, isTrue);
        expect(store.noteCommits, 1);
        store.gate.complete();
        await tester.pumpAndSettle();
        await repo.flushOrThrow();
        expect(
          repo.notebook(note.id)!.pages.first.objects.map((o) => o.id),
          latestIds,
        );
        expect(store.noteCommits, 1);
        expect(appCloseGuards.hasPendingChanges, isFalse);
        expect(tester.takeException(), isNull);
      } finally {
        if (!store.gate.isCompleted) store.gate.complete();
        await lifecycle(AppLifecycleState.resumed);
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox());
        await repo.close();
      }
    },
  );

  testWidgets(
    'failed editor save prevents backup of an older durable version',
    (tester) async {
      final original = SharePlatform.instance;
      final share = _ShareCapture();
      SharePlatform.instance = share;
      final store = MemoryKeyValueStore();
      final repo = await LibraryRepository.open(store: store);
      final note = await repo.createNotebook('未保存备份');
      try {
        await tester.pumpWidget(
          MaterialApp(
            home: EditorScreen(repository: repo, notebook: note),
          ),
        );
        await tester.pumpAndSettle();
        final editor = tester
            .widget<NoteCanvas>(find.byType(NoteCanvas))
            .editor;
        store.failNextCommit = true;
        editor.addObject(
          NoteObject(id: 'unsaved', type: ObjectType.text, text: '内存最新稿'),
        );
        await tester.pump(const Duration(minutes: 2));
        await tester.pumpAndSettle();
        final dynamic state = tester.state(find.byType(EditorScreen));
        await state.openSettings();
        await tester.pumpAndSettle();
        final dynamic base = tester.state(find.byType(settings.SettingsScreen));
        final backup = base.backup() as Future<void>;
        await tester.pumpAndSettle();
        await tester.tap(find.text('分享'));
        await tester.pumpAndSettle();
        expect(share.calls, isEmpty);
        expect(editor.page.objects.single.text, '内存最新稿');
        expect(repo.notebook(note.id)!.pages.first.objects, isEmpty);
        expect(appCloseGuards.hasPendingChanges, isTrue);
        expect(find.textContaining('分享失败'), findsOneWidget);
        await tester.tap(find.text('关闭'));
        await tester.pumpAndSettle();
        await backup;
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await repo.close();
        SharePlatform.instance = original;
      }
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );

  testWidgets(
    'replace from an open settings drawer protects the latest pending edits',
    (tester) async {
      final incoming = Notebook.blank(title: '传入版本');
      FilePicker.platform = _RestorePicker(
        const SafeArchiveCodec().encode(
          LibrarySnapshot(
            notebooks: [incoming],
            folders: [],
            settings: {},
            assets: {},
            assetBytes: {},
          ),
          backup: true,
        ),
      );
      final store = _GateStore();
      final repo = await LibraryRepository.open(store: store);
      final note = await repo.createNotebook('替换前最新版本');
      Future<void> progressUntil(bool Function() done) async {
        for (var i = 0; i < 150 && !done(); i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 20));
        }
        expect(done(), isTrue);
      }

      try {
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => Navigator.push<void>(
                    context,
                    MaterialPageRoute(
                      builder: (_) =>
                          EditorScreen(repository: repo, notebook: note),
                    ),
                  ),
                  child: const Text('笔记库'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('笔记库'));
        await tester.pumpAndSettle();
        final dynamic editorState = tester.state(find.byType(EditorScreen));
        await editorState.openSettings();
        await tester.pumpAndSettle();
        final editor = tester
            .widget<NoteCanvas>(find.byType(NoteCanvas))
            .editor;
        store.tracking = true;
        editor.addObject(
          NoteObject(id: 'a', type: ObjectType.text, text: 'first'),
        );
        await tester.pump(const Duration(minutes: 2));
        for (var i = 0; i < 10 && !store.blocked; i++) {
          await tester.pump();
        }
        expect(store.blocked, isTrue);
        editor.addObject(
          NoteObject(id: 'b', type: ObjectType.text, text: 'latest'),
        );
        final dynamic settingsState = tester.state(
          find.byType(settings.SettingsScreen),
        );
        var done = false;
        final Future<void> restoring = (settingsState.restore() as Future<void>)
            .then((_) => done = true);
        await tester.pump();
        expect(find.text('备份校验通过'), findsNothing);
        store.gate.complete();
        await progressUntil(() => find.text('备份校验通过').evaluate().isNotEmpty);
        await tester.pumpAndSettle();
        await tester.tap(find.text('替换当前笔记库'));
        await tester.pump();
        await tester.tap(find.text('开始恢复'));
        await progressUntil(() => done);
        await restoring;
        await tester.pumpAndSettle();
        expect(repo.notebooks.single.title, '传入版本');
        expect(find.byType(EditorScreen), findsNothing);
        expect(repo.hasRecoveryBackup, isTrue);
        var recovered = false;
        final recovery = repo.restorePreviousBackup().then(
          (_) => recovered = true,
        );
        await progressUntil(() => recovered);
        await recovery;
        final protected = repo.notebooks.single;
        expect(protected.title, '替换前最新版本');
        expect(protected.pages.first.objects.map((o) => o.text), [
          'first',
          'latest',
        ]);
        expect(tester.takeException(), isNull);
      } finally {
        if (!store.gate.isCompleted) store.gate.complete();
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(repo.close);
      }
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );

  testWidgets(
    'backup from an open settings drawer includes latest pending edits',
    (tester) async {
      final originalPlatform = SharePlatform.instance;
      final share = _ShareCapture();
      SharePlatform.instance = share;
      final store = _GateStore();
      final repo = await LibraryRepository.open(store: store);
      final note = await repo.createNotebook('备份保存屏障');
      try {
        await tester.pumpWidget(
          MaterialApp(
            home: EditorScreen(repository: repo, notebook: note),
          ),
        );
        await tester.pumpAndSettle();
        final dynamic editorState = tester.state(find.byType(EditorScreen));
        await editorState.openSettings();
        await tester.pumpAndSettle();
        final editor = tester
            .widget<NoteCanvas>(find.byType(NoteCanvas))
            .editor;
        store.tracking = true;
        editor.addObject(
          NoteObject(id: 'a', type: ObjectType.text, text: 'first'),
        );
        await tester.pump(const Duration(minutes: 2));
        for (var i = 0; i < 10 && !store.blocked; i++) {
          await tester.pump();
        }
        expect(store.blocked, isTrue);
        editor.addObject(
          NoteObject(id: 'b', type: ObjectType.text, text: 'latest'),
        );
        final dynamic settingsState = tester.state(
          find.byType(settings.SettingsScreen),
        );
        final backup = settingsState.backup() as Future<void>;
        await tester.pumpAndSettle();
        expect(share.calls, isEmpty);
        await tester.tap(find.text('分享'));
        await tester.pump();
        expect(share.calls, isEmpty);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        final pen = await tester.startGesture(
          const Offset(720, 500),
          kind: ui.PointerDeviceKind.stylus,
        );
        await pen.moveBy(const Offset(30, 20));
        await pen.up();
        await tester.pump();
        expect(
          editor.page.objects.map((o) => o.id),
          ['a', 'b'],
          reason: 'busy settings blocks undo and writing until the barrier completes',
        );
        store.gate.complete();
        for (var i = 0; i < 100 && share.calls.isEmpty; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 20));
        }
        expect(share.calls, hasLength(1));
        final archive = const SafeArchiveCodec().decode(
          await share.calls.single.files!.single.readAsBytes(),
          expectBackup: true,
        );
        expect(
          archive.snapshot.notebooks.single.pages.first.objects.map(
            (o) => o.id,
          ),
          ['a', 'b'],
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('关闭'));
        await tester.pumpAndSettle();
        await backup;
      } finally {
        if (!store.gate.isCompleted) store.gate.complete();
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(repo.close);
        SharePlatform.instance = originalPlatform;
      }
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );

  for (final exit in ['close guard', 'return to library']) {
    testWidgets('202 edit and undo operations drain latest before $exit', (
      tester,
    ) async {
      final store = _GateStore();
      final repo = await LibraryRepository.open(store: store);
      final note = await repo.createNotebook('写入合并');
      try {
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => Navigator.push<void>(
                    context,
                    MaterialPageRoute(
                      builder: (_) =>
                          EditorScreen(repository: repo, notebook: note),
                    ),
                  ),
                  child: const Text('笔记库'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('笔记库'));
        await tester.pumpAndSettle();
        store.tracking = true;
        final editor = tester
            .widget<NoteCanvas>(find.byType(NoteCanvas))
            .editor;
        editor.addObject(
          NoteObject(id: 'first', type: ObjectType.text, text: 'first'),
        );
        await tester.pump(const Duration(minutes: 2));
        for (var i = 0; i < 10 && !store.blocked; i++) {
          await tester.pump();
        }
        expect(store.blocked, isTrue);
        for (var i = 0; i < 100; i++) {
          editor.addObject(
            NoteObject(id: 'copy-$i', type: ObjectType.text, text: 'copy $i'),
          );
        }
        for (var i = 0; i < 101; i++) {
          editor.undo();
        }
        expect(editor.page.objects, isEmpty);
        expect(store.noteCommits, 1);
        expect(appCloseGuards.hasPendingChanges, isTrue);
        var completed = false;
        final dynamic state = tester.state(find.byType(EditorScreen));
        final Future<void> leaving =
            (exit == 'close guard'
                    ? appCloseGuards.prepareToClose()
                    : state.leave() as Future<void>)
                .then((_) => completed = true);
        await tester.pump();
        expect(completed, isFalse);
        expect(find.byType(EditorScreen), findsOneWidget);
        store.gate.complete();
        await tester.pumpAndSettle();
        await leaving;
        expect(
          store.noteCommits,
          2,
          reason: 'first in-flight write plus latest undo only',
        );
        expect(
          repo.notebook(note.id)!.pages.every((p) => p.objects.isEmpty),
          isTrue,
        );
        expect(appCloseGuards.hasPendingChanges, isFalse);
        if (exit == 'return to library') {
          expect(find.byType(EditorScreen), findsNothing);
          expect(find.text('笔记库'), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
      } finally {
        if (!store.gate.isCompleted) store.gate.complete();
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox());
        await repo.close();
      }
    }, timeout: const Timeout(Duration(seconds: 45)));
  }
}
