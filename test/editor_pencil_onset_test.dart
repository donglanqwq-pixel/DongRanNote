import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/interaction.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:lightweight_notes/ui/input_tool_button.dart';
import 'package:lightweight_notes/ui/library_screen.dart';

import 'support/editor_navigation.dart';

class _GatedStore extends MemoryKeyValueStore {
  Completer<void>? gate;
  @override
  Future<void> commit(
    Map<String, Uint8List> writes, {
    Set<String> deletes = const {},
  }) async {
    if (gate case final pause?) await pause.future;
    await super.commit(writes, deletes: deletes);
  }
}

void main() {
  testWidgets(
    'app theme does not rebuild for stroke storage but follows saved settings',
    (tester) async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      await tester.pumpWidget(NotesApp(repository: repo));
      await tester.pumpAndSettle();
      final app = find.byType(MaterialApp);
      final before = tester.widget<MaterialApp>(app);
      await repo.createNotebook('新笔记');
      await tester.pump();
      expect(tester.widget<MaterialApp>(app), same(before));
      await repo.saveSettings({'theme': 'dark'});
      await tester.pump();
      expect(tester.widget<MaterialApp>(app).themeMode, ThemeMode.dark);
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    },
  );

  testWidgets(
    'covered library skips storage updates, then refreshes on return',
    (tester) async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final note = await repo.createNotebook('正在书写');
      await tester.pumpWidget(NotesApp(repository: repo));
      await tester.pumpAndSettle();
      final dynamic library = tester.state(find.byType(LibraryScreen));
      final opened = library.open(note) as Future<void>;
      await tester.pumpAndSettle();
      expect(find.byType(EditorScreen), findsOneWidget);
      await repo.createNotebook('后台加入');
      await tester.pumpAndSettle();
      expect(find.text('后台加入', skipOffstage: false), findsNothing);
      await tapReturnToLibrary(tester);
      await tester.pumpAndSettle();
      expect(find.byType(EditorScreen), findsNothing);
      await opened;
      expect(find.text('后台加入'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    },
  );

  for (final narrow in [false, true]) {
    testWidgets(
      'first Pencil frame paints without rebuilding editor narrow=$narrow',
      (tester) async {
        await tester.runAsync(() async {
          await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
                rootBundle.load(
                  'packages/lucide_icons_flutter/assets/lucide.ttf',
                ),
              ))
              .load();
        });
        final size = narrow ? const Size(390, 820) : const Size(1024, 768);
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        tester.view.padding = const FakeViewPadding(top: 24);
        addTearDown(tester.view.reset);
        final store = _GatedStore();
        final repo = await LibraryRepository.open(store: store);
        final note = await repo.createNotebook('首帧', width: 1000, height: 1000);
        final boundary = GlobalKey();
        await tester.pumpWidget(
          MaterialApp(
            theme: narrow ? ThemeData.dark() : ThemeData.light(),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(narrow ? 1.4 : 1)),
              child: child!,
            ),
            home: RepaintBoundary(
              key: boundary,
              child: EditorScreen(repository: repo, notebook: note),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final finder = find.byType(NoteCanvas);
        final canvas = tester.widget<NoteCanvas>(finder);
        canvas.viewport.setTransform(
          scale: 1,
          rotation: 0,
          translation: Offset.zero,
        );
        await tester.pumpAndSettle();
        final before = tester.widget<NoteCanvas>(finder);
        final pen = await tester.startGesture(
          const Offset(155, 310),
          kind: ui.PointerDeviceKind.stylus,
        );
        await pen.moveTo(const Offset(188, 290));
        await pen.moveTo(const Offset(212, 337));
        await tester.pump();
        final state = tester.state<NoteCanvasState>(finder);
        expect(state.previewGeometrySampleCount, 3);
        expect(
          tester.widget<NoteCanvas>(finder),
          same(before),
          reason: 'contact alone must repaint the ink overlay, not rebuild the editor shell',
        );
        await tester.runAsync(() async {
          final raster =
              await (boundary.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage();
          final png = await raster.toByteData(format: ui.ImageByteFormat.png);
          raster.dispose();
          final out = await Directory(
            'artifacts/reports/verification/ipad-inking-20261117/pencil-onset',
          ).create(recursive: true);
          await File('${out.path}/onset-${narrow ? "narrow" : "wide"}.png')
              .writeAsBytes(png!.buffer.asUint8List());
        });
        store.gate = Completer<void>();
        await pen.up();
        await tester.pump(const Duration(minutes: 2));
        await tester.pumpAndSettle();
        expect(
          canvas.editor.page.objects.where((o) => o.type == ObjectType.ink),
          hasLength(1),
        );
        final second = await tester.startGesture(
          const Offset(160, 350),
          kind: ui.PointerDeviceKind.stylus,
        );
        await second.moveTo(const Offset(200, 370));
        await tester.pump();
        expect(state.previewGeometrySampleCount, 2);
        final duringSecond = tester.widget<NoteCanvas>(finder);
        store.gate!.complete();
        store.gate = null;
        await repo.flush();
        await tester.pump();
        expect(
          tester.widget<NoteCanvas>(finder),
          same(duringSecond),
          reason: 'completion of the previous autosave must not rebuild the next live stroke',
        );
        await second.up();
        await tester.pumpAndSettle();
        final beforeSwitch = tester.widget<NoteCanvas>(finder);
        canvas.coordinator.selectPencilTool(InputTool.eraser);
        await tester.pumpAndSettle();
        expect(
          tester
              .widgetList<InputToolButton>(find.byType(InputToolButton))
              .where((b) => b.pencilSelected)
              .single
              .label,
          contains('橡皮'),
        );
        expect(tester.widget<NoteCanvas>(finder), isNot(same(beforeSwitch)));
        await repo.flush();
        await tester.pumpWidget(const SizedBox());
        await repo.close();
      },
    );
  }
}
