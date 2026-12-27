import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/platform/native_drag_source.dart';
import 'package:lightweight_notes/ui/library_note_drag.dart';
import 'package:lightweight_notes/ui/library_screen.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';

void main() {
  for (final separated in [false, true]) {
    testWidgets(
      'Android held right/down cancel does not open drawer separated=$separated',
      (tester) async {
        final fixture = await _open(tester);
        final repo = fixture.$1;
        final note = repo.catalogEntries.first;
        final card = find.byKey(ValueKey('note-card-${note.id}'));
        final source = find
            .ancestor(of: card, matching: find.byType(LibraryNoteDragSource))
            .first;
        final originalElement = tester.element(source);
        final scaffold = tester.state<ScaffoldState>(
          find.byType(Scaffold).first,
        );
        final drag = await tester.startGesture(
          tester.getCenter(card),
          kind: PointerDeviceKind.touch,
        );
        await tester.pump(libraryItemHold + const Duration(milliseconds: 1));
        expect(
          tester
              .widget<Scaffold>(find.byType(Scaffold).first)
              .drawerEnableOpenDragGesture,
          false,
        );
        expect(
          tester.element(source),
          same(originalElement),
          reason: 'Holding must not remount the original source',
        );
        expect(
          find.byKey(const ValueKey('library-drag-preview')),
          findsNothing,
        );
        await drag.moveTo(const Offset(330, 630));
        if (separated) {
          await tester.pump();
          expect(
            find.byKey(const ValueKey('library-drag-preview')),
            findsOneWidget,
          );
          expect(scaffold.isDrawerOpen, false);
        }
        await drag.up();
        for (var i = 0; i < 12; i++) {
          await tester.pump(const Duration(milliseconds: 25));
          expect(
            scaffold.isDrawerOpen,
            false,
            reason: 'No release-time drawer flash or retained open',
          );
        }
        expect(repo.catalogEntries, hasLength(1));
        expect(repo.catalogEntry(note.id)!.folderId, isNull);
        expect(find.text('重命名'), findsNothing);
        expect(
          tester
              .widget<Scaffold>(find.byType(Scaffold).first)
              .drawerEnableOpenDragGesture,
          true,
        );
        final swipe = await tester.startGesture(tester.getCenter(card));
        await tester.pump(const Duration(milliseconds: 20));
        await swipe.moveBy(const Offset(210, 0));
        await tester.pump(const Duration(milliseconds: 20));
        await swipe.up();
        await tester.pumpAndSettle();
        expect(
          scaffold.isDrawerOpen,
          true,
          reason: 'Ordinary quick right swipe remains available on the card',
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await repo.close();
      },
    );
  }

  testWidgets(
    'Android stationary hold still opens menu and a light tap opens notebook',
    (tester) async {
      final fixture = await _open(tester);
      final repo = fixture.$1;
      final note = repo.catalogEntries.first;
      final card = find.byKey(ValueKey('note-card-${note.id}'));
      final touch = await tester.startGesture(tester.getCenter(card));
      await tester.pump(libraryItemHold + const Duration(milliseconds: 1));
      expect(find.text('重命名'), findsNothing);
      await touch.up();
      await tester.pumpAndSettle();
      expect(find.text('重命名'), findsOneWidget);
      expect(
        tester.state<ScaffoldState>(find.byType(Scaffold).first).isDrawerOpen,
        false,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('重命名'), findsNothing);
      await tester.tap(card);
      await tester.pumpAndSettle();
      expect(find.byType(EditorScreen), findsOneWidget);
      expect(
        tester.widget<EditorScreen>(find.byType(EditorScreen)).notebook.id,
        note.id,
      );
      expect(
        find.byKey(ValueKey('note-card-${note.id}')).hitTestable(),
        findsNothing,
        reason: 'Tap must open the original notebook',
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    },
  );

  testWidgets('Android held native takeover keeps source and commits once', (
    tester,
  ) async {
    final fixture = await _open(tester, folder: true);
    final repo = fixture.$1, calls = fixture.$2;
    final note = repo.catalogEntries.first;
    final folder = repo.folders.first;
    final card = find.byKey(ValueKey('note-card-${note.id}'));
    final source = find
        .ancestor(of: card, matching: find.byType(LibraryNoteDragSource))
        .first;
    final originalElement = tester.element(source);
    final press = await tester.startGesture(tester.getCenter(card));
    await tester.pump(libraryItemLift + const Duration(milliseconds: 1));
    await press.moveBy(const Offset(30, 30));
    await tester.pump();
    final id =
        (calls.lastWhere((call) => call.method == 'armDrag').arguments
                as Map)['id']
            as String;
    NativeDragRegistry.retain(id);
    NativeDragRegistry.started(id);
    await tester.pump();
    expect(tester.element(source), same(originalElement));
    final point = tester.getCenter(
      find.byKey(ValueKey('folder-card-${folder.id}')),
    );
    expect(NativeDragRegistry.target(id, point, true), true);
    expect(NativeDragRegistry.target(id, point, true), false);
    NativeDragRegistry.ended(id);
    NativeDragRegistry.release(id);
    await press.up();
    await tester.pumpAndSettle();
    await repo.flush();
    expect(repo.catalogEntries, hasLength(1));
    expect(repo.catalogEntry(note.id)!.folderId, folder.id);
    expect(
      tester.state<ScaffoldState>(find.byType(Scaffold).first).isDrawerOpen,
      false,
    );
    expect(calls.where((call) => call.method == 'armDrag'), hasLength(1));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await repo.close();
  });
}

Future<(LibraryRepository, List<MethodCall>)> _open(
  WidgetTester tester, {
  bool folder = false,
}) async {
  debugDefaultTargetPlatformOverride = TargetPlatform.android;
  addTearDown(() => debugDefaultTargetPlatformOverride = null);
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final calls = <MethodCall>[];
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(NativeDragRegistry.channel, (call) async {
    calls.add(call);
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(NativeDragRegistry.channel, null),
  );
  final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
  if (folder) await repo.createFolder('Target');
  final note = await repo.createNotebook('Original');
  await repo.setPinned(note.id, true);
  await tester.pumpWidget(MaterialApp(home: LibraryScreen(repository: repo)));
  await tester.pumpAndSettle();
  return (repo, calls);
}
