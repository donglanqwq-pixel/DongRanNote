import 'support/font_fixtures.dart';

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/platform/native_drag_source.dart';
import 'package:lightweight_notes/ui/library_screen.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  Future<void> mount(
    WidgetTester tester,
    LibraryRepository repo, {
    GlobalKey? boundary,
  }) async {
    tester.view.physicalSize = const Size(1400, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildNoteTheme(Brightness.light),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(padding: const EdgeInsets.only(top: 24, bottom: 16)),
            child: child!,
          ),
          home: LibraryScreen(repository: repo),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder folderCard(String id) => find.byKey(ValueKey('folder-card-$id'));
  Finder noteCard(String id) => find.byKey(ValueKey('note-card-$id'));
  final rootEntry = find.byKey(const ValueKey('sidebar-root-folder'));

  Future<void> loadFonts(WidgetTester tester) => tester.runAsync(() async {
    await (FontLoader(
      'NotoSansSC',
    )..addFont(loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf'))).load();
    await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
          rootBundle.load('packages/lucide_icons_flutter/assets/lucide.ttf'),
        ))
        .load();
  });

  Future<void> captureJpg(
    WidgetTester tester,
    GlobalKey boundary,
    String name,
  ) => tester.runAsync(() async {
    debugDisableShadows = false;
    try {
      final image =
          await (boundary.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary)
              .toImage(pixelRatio: 1);
      try {
        final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        final decoded = img.Image.fromBytes(
          width: image.width,
          height: image.height,
          bytes: data!.buffer,
          numChannels: 4,
          order: img.ChannelOrder.rgba,
        );
        final dir = Directory('artifacts/reports/verification/agent-pipe-trial/root-drop');
        await dir.create(recursive: true);
        await File('${dir.path}/$name.jpg')
            .writeAsBytes(img.encodeJpg(decoded, quality: 72));
      } finally {
        image.dispose();
      }
    } finally {
      debugDisableShadows = true;
    }
  });

  final rootOutline = find.byKey(const ValueKey('sidebar-root-drop-outline'));
  Border rootBorder(WidgetTester tester) {
    final decoration =
        tester.widget<Container>(rootOutline).foregroundDecoration!
            as BoxDecoration;
    return decoration.border! as Border;
  }

  Future<void> openFolder(WidgetTester tester, String id) async {
    await tester.tap(folderCard(id));
    await tester.pumpAndSettle();
  }

  testWidgets('mouse drag moves notebook from subfolder back to root', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final messenger = tester.binding.defaultBinaryMessenger;
    String? dragId;
    messenger.setMockMethodCallHandler(NativeDragRegistry.channel, (
      call,
    ) async {
      if (call.method == 'beginArmDrag') {
        dragId = call.arguments as String;
        NativeDragRegistry.started(dragId!);
      }
      return null;
    });
    addTearDown(
      () =>
          messenger.setMockMethodCallHandler(NativeDragRegistry.channel, null),
    );
    await loadFonts(tester);
    final store = MemoryKeyValueStore();
    final repo = await LibraryRepository.open(store: store);
    final folder = await repo.createFolder('课堂');
    final note = await repo.createNotebook('课堂笔记', folderId: folder.id);
    final boundary = GlobalKey();
    await mount(tester, repo, boundary: boundary);
    await openFolder(tester, folder.id);
    expect(noteCard(note.id), findsOneWidget);
    final sizeBefore = tester.getSize(rootEntry);
    final mouse = await tester.startGesture(
      tester.getCenter(noteCard(note.id)),
      kind: PointerDeviceKind.mouse,
    );
    await mouse.moveBy(const Offset(-40, 0));
    await tester.pump();
    final target = tester.getCenter(rootEntry);
    await mouse.moveTo(target);
    expect(NativeDragRegistry.target(dragId!, target, false), isTrue);
    await tester.pump();
    expect(rootBorder(tester).top.color, const Color(0xff3b82f6));
    expect(rootBorder(tester).top.width, 2);
    expect(
      tester.widget<ListTile>(rootEntry).tileColor,
      const Color(0x333b82f6),
    );
    expect(tester.getSize(rootEntry), sizeBefore);
    await captureJpg(tester, boundary, 'root-drop-hover-light');
    expect(NativeDragRegistry.target(dragId!, target, true), isTrue);
    NativeDragRegistry.ended(dragId!);
    NativeDragRegistry.release(dragId!);
    await mouse.up();
    await tester.pumpAndSettle();
    expect(repo.notebook(note.id)!.folderId, isNull);
    expect(noteCard(note.id), findsNothing);
    expect(rootBorder(tester).top.width, 1);
    await tester.tap(rootEntry);
    await tester.pumpAndSettle();
    expect(noteCard(note.id), findsOneWidget);
    await captureJpg(tester, boundary, 'root-drop-after-move-light');
    await tester.pumpWidget(const SizedBox());
    await repo.close();

    final reopened = await LibraryRepository.open(store: store);
    expect(reopened.notebook(note.id)!.folderId, isNull);
    expect(reopened.notebooks.where((n) => n.folderId == folder.id), isEmpty);
    await mount(tester, reopened);
    expect(noteCard(note.id), findsOneWidget);
    expect(folderCard(folder.id), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await reopened.close();
  });

  testWidgets('touch moves a notebook after 225ms without opening its menu', (
    tester,
  ) async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final folder = await repo.createFolder('课堂');
    final note = await repo.createNotebook('课堂笔记', folderId: folder.id);
    await mount(tester, repo);
    await openFolder(tester, folder.id);
    final touch = await tester.startGesture(
      tester.getCenter(noteCard(note.id)),
      kind: PointerDeviceKind.touch,
    );
    await tester.pump(const Duration(milliseconds: 224));
    expect(find.byKey(const ValueKey('library-drag-preview')), findsNothing);
    await tester.pump(const Duration(milliseconds: 1));
    expect(find.byKey(const ValueKey('library-drag-preview')), findsNothing);
    await touch.moveBy(const Offset(0, -40));
    await tester.pump();
    expect(find.byKey(const ValueKey('library-drag-preview')), findsOneWidget);
    await touch.moveTo(tester.getCenter(rootEntry));
    await tester.pump();
    expect(rootBorder(tester).top.width, 2);
    await touch.up();
    await tester.pumpAndSettle();
    expect(repo.notebook(note.id)!.folderId, isNull);
    expect(noteCard(note.id), findsNothing);
    await tester.tap(rootEntry);
    await tester.pumpAndSettle();
    expect(noteCard(note.id), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await repo.close();
  });

  testWidgets('cancelled or invalid drops keep notebook in its folder', (
    tester,
  ) async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final folder = await repo.createFolder('课堂');
    final note = await repo.createNotebook('课堂笔记', folderId: folder.id);
    // Exercise Flutter drag cancellation without an OS drag owner.
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final rootNote = await repo.createNotebook('根目录笔记');
    await mount(tester, repo);
    await openFolder(tester, folder.id);
    Future<TestGesture> begin() async {
      final pointer = await tester.startGesture(
        tester.getCenter(noteCard(note.id)),
        kind: PointerDeviceKind.mouse,
      );
      await pointer.moveBy(const Offset(-40, 0));
      await tester.pump();
      return pointer;
    }

    final cancel = await begin();
    await cancel.moveTo(tester.getCenter(rootEntry));
    await tester.pump();
    expect(rootBorder(tester).top.width, 2);
    await cancel.cancel();
    await tester.pumpAndSettle();
    expect(repo.notebook(note.id)!.folderId, folder.id);
    expect(rootBorder(tester).top.width, 1);
    final invalid = await begin();
    await invalid.moveTo(const Offset(700, 50));
    await invalid.up();
    await tester.pumpAndSettle();
    expect(repo.notebook(note.id)!.folderId, folder.id);

    await tester.tap(rootEntry);
    await tester.pumpAndSettle();
    final atRoot = await tester.startGesture(
      tester.getCenter(noteCard(rootNote.id)),
      kind: PointerDeviceKind.mouse,
    );
    await atRoot.moveBy(const Offset(-40, 0));
    await tester.pump();
    await atRoot.moveTo(tester.getCenter(rootEntry));
    await tester.pump();
    expect(rootBorder(tester).top.color, Colors.transparent);
    await atRoot.up();
    await tester.pumpAndSettle();
    expect(repo.notebook(rootNote.id)!.folderId, isNull);

    final draggable = find.byWidgetPredicate(
      (widget) => widget is Draggable<String> && widget.data == rootNote.id,
    );
    await tester.tap(find.byKey(const ValueKey('library-select')));
    await tester.pumpAndSettle();
    expect(tester.widget<Draggable<String>>(draggable).maxSimultaneousDrags, 0);
    await tester.tap(find.byKey(const ValueKey('library-select')));
    await tester.pumpAndSettle();

    await repo.trashNotebooks([note.id]);
    await tester.tap(find.text('回收站'));
    await tester.pumpAndSettle();
    expect(noteCard(note.id), findsOneWidget);
    final trashedDraggable = find.byWidgetPredicate(
      (widget) => widget is Draggable<String> && widget.data == note.id,
    );
    expect(
      tester.widget<Draggable<String>>(trashedDraggable).maxSimultaneousDrags,
      0,
    );
    final trashed = await tester.startGesture(
      tester.getCenter(noteCard(note.id)),
      kind: PointerDeviceKind.mouse,
    );
    await trashed.moveBy(const Offset(-40, 0));
    await tester.pump();
    expect(find.byKey(const ValueKey('library-drag-preview')), findsNothing);
    await trashed.moveTo(tester.getCenter(rootEntry));
    await trashed.up();
    await tester.pumpAndSettle();
    expect(repo.notebook(note.id)!.deletedAt, isNotNull);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await repo.close();
  });

  testWidgets('an Apple Pencil still moves a card without starting export', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final folder = await repo.createFolder('教室');
    final note = await repo.createNotebook('笔拖动', folderId: folder.id);
    await mount(tester, repo);
    await openFolder(tester, folder.id);
    final pencil = await tester.startGesture(
      tester.getCenter(noteCard(note.id)),
      kind: PointerDeviceKind.stylus,
    );
    await pencil.moveBy(const Offset(-30, 0));
    await tester.pump();
    expect(find.byKey(const ValueKey('library-drag-preview')), findsOneWidget);
    await pencil.moveTo(tester.getCenter(rootEntry));
    await pencil.up();
    await tester.pumpAndSettle();
    expect(repo.catalogEntry(note.id)!.folderId, isNull);
    await tester.pumpWidget(const SizedBox());
    await repo.close();
  });
}
