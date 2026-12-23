import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

import 'support/font_fixtures.dart';

// Repository writes yield through zero-delay timers in the widget fake zone.
// Keep their store and operations in that zone while advancing its clock.
Future<T> _driveStorage<T>(WidgetTester tester, Future<T> operation) async {
  var done = false;
  operation.then<void>(
    (_) => done = true,
    onError: (Object _) {
      done = true;
    },
  );
  for (var i = 0; !done && i < 100; i++) {
    await tester.pump(const Duration(milliseconds: 1));
  }
  expect(done, isTrue, reason: 'locked44 fixture storage did not settle');
  return await operation;
}

void main() {
  testWidgets(
    'locked44 editor locks selected image and admits first Pencil stroke',
    (tester) async {
      tester.view.physicalSize = const Size(1180, 844);
      tester.view.devicePixelRatio = 1;
      tester.view.padding = const FakeViewPadding(top: 24, bottom: 24);
      tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 24);
      addTearDown(tester.view.reset);
      await tester.runAsync(() async {
        for (final font in {
          'NotoSansSC': 'assets/fonts/NotoSansSC-Regular.ttf',
          'packages/lucide_icons_flutter/Lucide':
              'packages/lucide_icons_flutter/assets/lucide.ttf',
          'MaterialIcons': 'fonts/MaterialIcons-Regular.otf',
        }.entries) {
          await (FontLoader(
            font.key,
          )..addFont(loadFontFixture(font.value))).load();
        }
      });
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      await _driveStorage(
        tester,
        repo.saveSettings({
          'theme': 'light',
          'fingerTool': 'lasso',
          'objectSnap': false,
        }),
      );
      final pixels = img.Image(width: 340, height: 360);
      img.fill(pixels, color: img.ColorRgb8(216, 225, 230));
      img.drawRect(
        pixels,
        x1: 10,
        y1: 10,
        x2: 329,
        y2: 349,
        color: img.ColorRgb8(130, 151, 166),
        thickness: 2,
      );
      final asset = await _driveStorage(
        tester,
        repo.putAsset(
          Uint8List.fromList(img.encodePng(pixels)),
          filename: 'locked44-editor.png',
          mimeType: 'image/png',
        ),
      );
      final background = NoteObject(
        id: 'background',
        type: ObjectType.image,
        assetId: asset.id,
        position: const Offset(30, 90),
        width: 340,
        height: 360,
      );
      final foreground = NoteObject(
        id: 'foreground',
        type: ObjectType.text,
        position: const Offset(100, 160),
        width: 160,
        height: 36,
        text: 'Foreground text',
        fontSize: 20,
      );
      final note = Notebook(
        id: 'locked44-editor',
        title: '固定背景入口',
        pages: [
          NotePage(
            id: 'page',
            width: 400,
            height: 500,
            objects: [background, foreground],
          ),
        ],
      );
      await _driveStorage(tester, repo.saveNotebook(note));
      final boundary = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: NotesApp(repository: repo),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(note.title));
      await tester.pumpAndSettle();
      final canvasFinder = find.byType(NoteCanvas);
      final canvas = tester.widget<NoteCanvas>(canvasFinder);
      final canvasState = tester.state<NoteCanvasState>(canvasFinder);
      Offset screen(Offset local) =>
          tester.getTopLeft(canvasFinder) + canvasState.pageToScreen(local);
      Future<img.Image> capture(String stage) async => (await tester.runAsync(
        () async {
          final rendered =
              await (boundary.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage();
          try {
            final bytes = await rendered.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            );
            final image = img.Image.fromBytes(
              width: rendered.width,
              height: rendered.height,
              bytes: bytes!.buffer,
              numChannels: 4,
              order: img.ChannelOrder.rgba,
            );
            final file = File('artifacts/reports/verification/locked44/editor-$stage.jpg');
            await file.parent.create(recursive: true);
            await file.writeAsBytes(img.encodeJpg(image, quality: 85));
            return image;
          } finally {
            rendered.dispose();
          }
        },
      ))!;
      Future<void> drag(Offset from, Offset to, PointerDeviceKind kind) async {
        final start = screen(from);
        final end = screen(to);
        final visibleCanvas = tester
            .getRect(canvasFinder)
            .intersect(
              Offset.zero &
                  (tester.view.physicalSize / tester.view.devicePixelRatio),
            );
        expect(
          visibleCanvas.contains(start),
          isTrue,
          reason: 'drag start must be on the visible canvas: $start',
        );
        expect(
          visibleCanvas.contains(end),
          isTrue,
          reason: 'drag end must be on the visible canvas: $end',
        );
        final gesture = await tester.startGesture(start, kind: kind);
        await gesture.moveTo(end, timeStamp: const Duration(milliseconds: 60));
        await gesture.up(timeStamp: const Duration(milliseconds: 90));
        await tester.pumpAndSettle();
      }

      await tester.tapAt(screen(const Offset(75, 125)));
      await tester.pumpAndSettle();
      expect(canvas.editor.selection, {'background'});
      expect(
        canvasState.externalSelectionBounds(screen(const Offset(75, 125))),
        isNotNull,
      );
      await capture('before-lock');
      await tester.ensureVisible(find.byTooltip('锁定'));
      await tester.tap(find.byTooltip('锁定'));
      await tester.pumpAndSettle();
      final locked = canvas.editor.page.objects.first;
      expect(locked.locked, isTrue);
      expect(canvas.editor.selection, {'background'});
      expect(
        canvasState.externalSelectionBounds(screen(const Offset(75, 125))),
        isNull,
      );
      final before = await capture('locked');
      final undoCount = canvas.editor.undoCount;
      await drag(
        const Offset(90, 235),
        const Offset(230, 235),
        PointerDeviceKind.stylus,
      );
      expect(canvas.editor.page.objects, hasLength(3));
      expect(canvas.editor.page.objects.last.type, ObjectType.ink);
      expect(canvas.editor.page.objects.first.toJson(), locked.toJson());
      expect(canvas.editor.page.objects[1].toJson(), foreground.toJson());
      expect(canvas.editor.undoCount, undoCount + 1);
      expect(canvas.editor.hasTransaction, isFalse);
      final after = await capture('first-ink');
      final sample = screen(const Offset(160, 235));
      expect(
        after.getPixel(sample.dx.round(), sample.dy.round()).toList(),
        isNot(before.getPixel(sample.dx.round(), sample.dy.round()).toList()),
      );
      await tester.tapAt(screen(const Offset(75, 125)));
      await tester.pumpAndSettle();
      expect(canvas.editor.selection, {'background'});
      await tester.ensureVisible(find.byTooltip('解锁'));
      await tester.tap(find.byTooltip('解锁'));
      await tester.pumpAndSettle();
      expect(canvas.editor.page.objects.first.locked, isFalse);
      expect(canvas.editor.selection, {'background'});
      expect(
        canvasState.externalSelectionBounds(screen(const Offset(75, 125))),
        isNotNull,
      );
      await drag(
        const Offset(75, 125),
        const Offset(100, 145),
        PointerDeviceKind.touch,
      );
      expect(
        canvas.editor.page.objects.first.position,
        isNot(background.position),
      );
      expect(canvas.editor.page.objects.last.type, ObjectType.ink);
      await capture('unlocked-moved');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await repo.close();
    },
  );

  for (final narrow in [false, true]) {
    final variant = narrow ? 'narrow-dark-large-safe' : 'wide-light';
    testWidgets(
      'locked45 editor majority lasso unlocks all and undo restores $variant',
      (tester) async {
        final size = narrow ? const Size(390, 844) : const Size(1180, 844);
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        tester.view.padding = const FakeViewPadding(top: 24, bottom: 24);
        tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 24);
        tester.platformDispatcher.textScaleFactorTestValue = narrow ? 1.6 : 1;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await tester.runAsync(() async {
          for (final font in {
            'NotoSansSC': 'assets/fonts/NotoSansSC-Regular.ttf',
            'packages/lucide_icons_flutter/Lucide':
                'packages/lucide_icons_flutter/assets/lucide.ttf',
            'MaterialIcons': 'fonts/MaterialIcons-Regular.otf',
          }.entries) {
            await (FontLoader(
              font.key,
            )..addFont(loadFontFixture(font.value))).load();
          }
        });
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        await _driveStorage(
          tester,
          repo.saveSettings({
            'theme': narrow ? 'dark' : 'light',
            'fingerTool': 'lasso',
            'objectSnap': false,
          }),
        );
        final y = narrow ? 300.0 : 180.0;
        final original = [
          for (var i = 0; i < 2; i++)
            NoteObject(
              id: 'locked-$i',
              type: ObjectType.shape,
              position: Offset(70 + i * 90, y),
              width: 36,
              height: 30,
              shape: i == 0 ? ShapeKind.rectangle : ShapeKind.ellipse,
              fillColor: 0xff719dc5,
              color: 0xff355f83,
              locked: true,
            ),
          NoteObject(
            id: 'editable-text',
            type: ObjectType.text,
            position: Offset(250, y),
            width: 85,
            height: 30,
            text: '前景',
            fontFamily: 'NotoSansSC',
            fontSize: 20,
          ),
        ];
        final note = Notebook(
          id: 'locked45-$variant',
          title: '多数固定选区',
          pages: [
            NotePage(
              id: 'page',
              width: 400,
              height: 600,
              background: PageBackground(
                theme: narrow ? PaperTheme.dark : PaperTheme.light,
              ),
              objects: original,
            ),
          ],
        );
        await _driveStorage(tester, repo.saveNotebook(note));
        final boundary = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: NotesApp(repository: repo),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text(note.title));
        await tester.pumpAndSettle();
        final canvasFinder = find.byType(NoteCanvas);
        final canvas = tester.widget<NoteCanvas>(canvasFinder);
        final state = tester.state<NoteCanvasState>(canvasFinder);
        Offset screen(Offset point) =>
            tester.getTopLeft(canvasFinder) + state.pageToScreen(point);
        Future<void> capture(String stage) async {
          await tester.runAsync(() async {
            final rendered =
                await (boundary.currentContext!.findRenderObject()!
                        as RenderRepaintBoundary)
                    .toImage();
            try {
              final bytes = await rendered.toByteData(
                format: ui.ImageByteFormat.rawRgba,
              );
              final image = img.Image.fromBytes(
                width: rendered.width,
                height: rendered.height,
                bytes: bytes!.buffer,
                numChannels: 4,
                order: img.ChannelOrder.rgba,
              );
              final file = File(
                'artifacts/reports/verification/locked45/$variant-$stage.jpg',
              );
              await file.parent.create(recursive: true);
              await file.writeAsBytes(img.encodeJpg(image, quality: 85));
            } finally {
              rendered.dispose();
            }
          });
        }

        final path = [
          Offset(50, y - 25),
          Offset(350, y - 25),
          Offset(350, y + 50),
          Offset(50, y + 50),
          Offset(50, y - 25),
        ].map(screen).toList();
        final visible = tester
            .getRect(canvasFinder)
            .intersect(Offset.zero & size);
        for (final point in path) {
          expect(
            visible.contains(point),
            isTrue,
            reason: 'lasso must stay visible: $point',
          );
        }
        final undoBefore = canvas.editor.undoCount;
        final lasso = await tester.startGesture(
          path.first,
          kind: PointerDeviceKind.touch,
        );
        for (var i = 1; i < path.length; i++) {
          await lasso.moveTo(
            path[i],
            timeStamp: Duration(milliseconds: i * 50),
          );
        }
        await lasso.up(timeStamp: const Duration(milliseconds: 250));
        await tester.pumpAndSettle();
        expect(canvas.editor.selection, {
          'locked-0',
          'locked-1',
          'editable-text',
        });
        expect(canvas.editor.selectedObjects, hasLength(3));
        expect(canvas.editor.undoCount, undoBefore);
        final unlock = find.byTooltip('解锁');
        await tester.ensureVisible(unlock);
        await tester.pumpAndSettle();
        expect(unlock.hitTestable(), findsOneWidget);
        final unlockBounds = tester.getRect(unlock);
        expect(unlockBounds.top, greaterThanOrEqualTo(24));
        expect(unlockBounds.bottom, lessThanOrEqualTo(size.height - 24));
        expect(unlockBounds.left, greaterThanOrEqualTo(0));
        expect(unlockBounds.right, lessThanOrEqualTo(size.width));
        await capture('majority-selected');
        await tester.tap(unlock);
        await tester.pumpAndSettle();
        expect(canvas.editor.selection, {
          'locked-0',
          'locked-1',
          'editable-text',
        });
        expect(
          canvas.editor.selectedObjects.every((object) => !object.locked),
          isTrue,
        );
        expect(
          canvas.editor.page.objects.map((object) => object.toJson()).toList(),
          original
              .map((object) => object.copyWith(locked: false).toJson())
              .toList(),
        );
        expect(canvas.editor.undoCount, undoBefore + 1);
        expect(canvas.editor.hasTransaction, isFalse);
        await capture('all-unlocked');
        await tester.tap(find.byTooltip('撤销'));
        await tester.pumpAndSettle();
        expect(
          canvas.editor.page.objects.map((object) => object.toJson()).toList(),
          original.map((object) => object.toJson()).toList(),
        );
        expect(canvas.editor.undoCount, undoBefore);
        expect(canvas.editor.hasTransaction, isFalse);
        await capture('undo-restored');
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        await repo.close();
      },
    );
  }
}
