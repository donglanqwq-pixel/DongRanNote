import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/platform/native_drag_source.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/library_screen.dart';
import 'package:material_ui/material_ui.dart';

import 'support/font_fixtures.dart';

void main() {
  for (final phone in [false, true]) {
    testWidgets(
      'iOS phone=$phone ordinary card distinguishes menu, scroll, local drag and native takeover',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        tester.view.physicalSize = phone
            ? const Size(390, 844)
            : const Size(1194, 834);
        tester.view.padding = const FakeViewPadding(top: 24, bottom: 20);
        tester.platformDispatcher.textScaleFactorTestValue = phone ? 1.5 : 1;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final calls = <MethodCall>[];
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(NativeDragRegistry.channel, (
          call,
        ) async {
          calls.add(call);
          if (call.method == 'disarmDrag') {
            NativeDragRegistry.discardUnretained(call.arguments as String);
          }
          return null;
        });
        addTearDown(
          () => messenger.setMockMethodCallHandler(
            NativeDragRegistry.channel,
            null,
          ),
        );
        await tester.runAsync(() async {
          for (final entry in {
            'NotoSansSC': 'assets/fonts/NotoSansSC-Regular.ttf',
            'packages/lucide_icons_flutter/Lucide':
                'packages/lucide_icons_flutter/assets/lucide.ttf',
          }.entries) {
            await (FontLoader(
              entry.key,
            )..addFont(loadFontFixture(entry.value))).load();
          }
        });
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        final folder = await repo.createFolder('目标文件夹');
        for (var i = 0; i < 28; i++) {
          await repo.createNotebook('课堂记录 $i');
        }
        final note = await repo.createNotebook('手势核对');
        await repo.setPinned(note.id, true);
        final boundary = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildNoteTheme(phone ? Brightness.dark : Brightness.light),
              home: LibraryScreen(repository: repo),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final card = find.byKey(ValueKey('note-card-${note.id}'));
        expect(card, findsOneWidget);
        final source = tester.widget<NativeDragSource>(
          find
              .ancestor(of: card, matching: find.byType(NativeDragSource))
              .first,
        );
        expect(source.moveAfterHold, const Duration(milliseconds: 225));
        expect(source.dragSlop, 12);
        expect(source.prepareFile, isNotNull);

        Future<void> capture(String name) async {
          await tester.runAsync(() async {
            final image =
                await (boundary.currentContext!.findRenderObject()!
                        as RenderRepaintBoundary)
                    .toImage();
            try {
              final data = await image.toByteData(
                format: ui.ImageByteFormat.png,
              );
              final dir = Directory('artifacts/reports/verification/ipad-hold');
              await dir.create(recursive: true);
              await File('${dir.path}/${phone ? 'phone-' : ''}$name.png')
                  .writeAsBytes(data!.buffer.asUint8List());
            } finally {
              image.dispose();
            }
          });
        }

        final touch = await tester.startGesture(tester.getCenter(card));
        await tester.pump(const Duration(seconds: 1));
        final arm = calls.lastWhere((call) => call.method == 'armDrag');
        expect((arm.arguments as Map)['moveAfterHoldMs'], 225);
        expect(find.text('重命名'), findsNothing);
        expect(
          find.byKey(const ValueKey('card-menu-live-source')),
          findsNothing,
        );
        await capture('held-no-menu');
        await touch.moveBy(const Offset(8, 0));
        await tester.pump();
        await touch.up();
        await tester.pumpAndSettle();
        expect(find.text('重命名'), findsOneWidget);
        final live = find.byKey(const ValueKey('card-menu-live-source'));
        expect(
          find.descendant(of: live, matching: find.text('手势核对')),
          findsOneWidget,
        );
        await capture('released-menu');
        expect(tester.takeException(), isNull);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.text('重命名'), findsNothing);
        // Even when UIKit arms file export but never starts a drag, the
        // scrollable library must still accept a normal, unselected card.
        final preview = find.byKey(const ValueKey('library-drag-preview'));
        final origin = tester.getCenter(card);
        final swipe = await tester.startGesture(origin);
        await swipe.moveBy(const Offset(0, -50));
        await tester.pump(const Duration(milliseconds: 300));
        await swipe.moveBy(const Offset(0, -65));
        await tester.pump();
        expect(preview, findsNothing);
        expect(tester.getCenter(card).dy, lessThan(origin.dy));
        await swipe.up();
        await tester.pumpAndSettle();
        Scrollable.of(tester.element(card)).position.jumpTo(0);
        await tester.pumpAndSettle();

        final takeover = await tester.startGesture(tester.getCenter(card));
        await tester.pump(const Duration(milliseconds: 250));
        await takeover.moveBy(const Offset(0, 40));
        await tester.pump();
        expect(preview, findsOneWidget);
        final armed = calls.lastWhere((call) => call.method == 'armDrag');
        final id = (armed.arguments as Map)['id'] as String;
        NativeDragRegistry.retain(id);
        NativeDragRegistry.started(id);
        await tester.pumpAndSettle();
        expect(preview, findsNothing);
        expect(repo.notebook(note.id)!.folderId, isNull);
        NativeDragRegistry.ended(id);
        NativeDragRegistry.release(id);
        await takeover.up();
        await tester.pumpAndSettle();

        final drag = await tester.startGesture(tester.getCenter(card));
        await tester.pump(const Duration(milliseconds: 550));
        await drag.moveBy(const Offset(0, 42));
        await tester.pump(const Duration(milliseconds: 120));
        expect(preview, findsOneWidget);
        expect(tester.getCenter(card), origin);
        await capture('ordinary-drag');
        final destination = find.byKey(ValueKey('folder-card-${folder.id}'));
        await drag.moveTo(tester.getCenter(destination));
        await tester.pump();
        await drag.up();
        await tester.pumpAndSettle();
        expect(repo.notebook(note.id)!.folderId, folder.id);
        expect(find.text('重命名'), findsNothing);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
}
