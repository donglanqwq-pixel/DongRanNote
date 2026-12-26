import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/platform/note_sync_controller.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/note_sync_panel.dart';
import 'package:lightweight_notes/ui/note_sync_local_scope_dialog.dart';
import 'package:lightweight_notes/ui/menu_motion.dart';

import 'note_sync_dialog_test.dart' show FakeSyncController;
import 'support/font_fixtures.dart';

const release = NoteSyncLocalApp(
  name: 'Neri vivo',
  applicationId: 'moe.ouom.neriplayer.vivo',
  apkSignerSha256:
      '70ba48ad41fc46f30270a7fe86cd057915cc6a15b6a2bc509a1922a632618a67',
);

class LocalController extends FakeSyncController {
  @override
  bool get supportsLocalEnrollment => true;
  NoteSyncLocalScope scope = NoteSyncLocalScope(revision: 9, apps: []);
  int scopeSaves = 0;
  bool failScope = false;
  Completer<void>? saving;
  Completer<void>? loadingScope;
  @override
  Future<List<NoteSyncLocalApp>> localTrustedApps() async => [release];
  @override
  Future<NoteSyncLocalScope> localEnrollmentScope() async {
    await loadingScope?.future;
    return scope;
  }

  @override
  Future<void> setLocalEnrollmentScope(
    NoteSyncLocalScope original,
    List<NoteSyncLocalApp> approved,
  ) async {
    expect(original.revision, scope.revision);
    await saving?.future;
    if (failScope) throw StateError('409');
    scopeSaves++;
    scope = NoteSyncLocalScope(revision: scope.revision + 1, apps: approved);
  }
}

void main() {
  Future<void> open(
    WidgetTester tester,
    LocalController controller, {
    bool scope = false,
    Brightness brightness = Brightness.light,
    GlobalKey? boundary,
    bool settle = true,
  }) async {
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: MaterialApp(
          key: UniqueKey(),
          debugShowCheckedModeBanner: false,
          theme: buildNoteTheme(brightness),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => !scope
                    ? showNoteSyncPanel(context, controller)
                    : showDialog<void>(
                        context: context,
                        barrierDismissible: false,
                        builder: (_) =>
                            NoteSyncLocalScopeDialog(controller: controller),
                      ),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
    }
  }

  Finder choice() => find.byKey(ValueKey(('note-sync-local-app', release.key)));

  testWidgets(
    'scope loading animates and busy reversal cancels late selection',
    (tester) async {
      final controller = LocalController()..loadingScope = Completer<void>();
      await open(tester, controller, scope: true, settle: false);
      final apps = find.byKey(const ValueKey('note-sync-local-apps-presence'));
      expect(tester.getSize(apps).height, 0);
      controller.loadingScope!.complete();
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 110));
      final halfway = tester.getSize(apps).height;
      expect(halfway, greaterThan(0));
      await tester.pump(const Duration(milliseconds: 110));
      await tester.pump();
      expect(tester.getSize(apps).height, greaterThan(halfway));
      await tester.pumpAndSettle();
      final gesture = await tester.startGesture(tester.getCenter(choice()));
      controller.saving = Completer<void>();
      controller.failScope = true;
      tester
          .widget<FilledButton>(
            find.byKey(const ValueKey('note-sync-local-confirm')),
          )
          .onPressed!();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 110));
      expect(tester.widget<TextButton>(choice()).onPressed, isNull);
      await gesture.up();
      await tester.pump();
      expect(
        tester
            .widget<Checkbox>(
              find.descendant(of: choice(), matching: find.byType(Checkbox)),
            )
            .value,
        isFalse,
      );
      controller.saving!.complete();
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 55));
      final progress = find.byType(LinearProgressIndicator);
      expect(progress, findsOneWidget);
      expect(
        NoteMotionInteraction.enabledOf(tester.element(progress)),
        isFalse,
      );
      await tester.pumpAndSettle();
      expect(progress, findsNothing);
      expect(controller.scopeSaves, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'automatic association ignores legacy local enrollment capability',
    (tester) async {
      final controller = LocalController();
      await open(tester, controller);
      expect(find.byType(TextFormField), findsNothing);
      expect(find.text('同机加入'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('note-sync-configure')));
      await tester.pumpAndSettle();
      expect(controller.associations, 1);
      expect(controller.configurations, 0);
      expect(controller.approvals, 0);
    },
  );

  testWidgets(
    'scope stages exact release until confirmation and failed CAS requires reread',
    (tester) async {
      final controller = LocalController();
      await open(tester, controller, scope: true);
      await tester.tap(choice());
      await tester.pumpAndSettle();
      expect(controller.scopeSaves, 0);
      controller.failScope = true;
      await tester.tap(find.byKey(const ValueKey('note-sync-local-confirm')));
      await tester.pumpAndSettle();
      expect(controller.scope.apps, isEmpty);
      expect(find.text('可信范围未保存，请重新读取后重试'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(
              find.byKey(const ValueKey('note-sync-local-confirm')),
            )
            .onPressed,
        isNull,
      );
      controller.failScope = false;
      await tester.tap(find.text('重新读取'));
      await tester.pumpAndSettle();
      await tester.tap(choice());
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('note-sync-local-confirm')));
      await tester.pumpAndSettle();
      expect(controller.scope.apps.single.key, release.key);
      expect(controller.approvals, 0);
    },
  );

  testWidgets(
    'cancel preserves existing unknown release identities without expanding scope',
    (tester) async {
      final controller = LocalController()
        ..scope = NoteSyncLocalScope(
          revision: 4,
          apps: [
            const NoteSyncLocalApp(
              applicationId: 'old.publisher.app',
              apkSignerSha256: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
            ),
          ],
        );
      await open(tester, controller, scope: true);
      expect(find.text('old.publisher.app'), findsOneWidget);
      await tester.tap(choice());
      await tester.pumpAndSettle();
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(controller.scopeSaves, 0);
      expect(controller.scope.apps.single.applicationId, 'old.publisher.app');
    },
  );

  for (final layout in ['wide', 'narrow-large', 'short-keyboard']) {
    for (final brightness in Brightness.values) {
      testWidgets('local scope render $layout ${brightness.name}', (
        tester,
      ) async {
        final size = layout == 'wide'
            ? const Size(1100, 850)
            : layout == 'short-keyboard'
            ? const Size(390, 650)
            : const Size(390, 844);
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        tester.view.padding = const FakeViewPadding(
          top: 30,
          bottom: 24,
          left: 8,
          right: 8,
        );
        tester.platformDispatcher.textScaleFactorTestValue = layout == 'wide'
            ? 1
            : 1.8;
        if (layout == 'short-keyboard') {
          tester.view.viewInsets = const FakeViewPadding(bottom: 230);
        }
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPadding);
        addTearDown(tester.view.resetViewInsets);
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
        final boundary = GlobalKey();
        final controller = LocalController();
        await open(
          tester,
          controller,
          scope: true,
          brightness: brightness,
          boundary: boundary,
        );
        expect(tester.takeException(), isNull);
        final confirm = find.byKey(const ValueKey('note-sync-local-confirm'));
        await tester.ensureVisible(confirm);
        await tester.pumpAndSettle();
        final rect = tester.getRect(confirm);
        expect(
          rect.bottom,
          lessThanOrEqualTo(
            size.height - 24 - (layout == 'short-keyboard' ? 230 : 0),
          ),
        );
        expect(rect.height, greaterThanOrEqualTo(44));
        expect(
          tester.getTopLeft(find.text('同机可信应用')).dy,
          greaterThanOrEqualTo(30),
        );
        await tester.runAsync(() async {
          final rendered =
              await (boundary.currentContext!.findRenderObject()
                      as RenderRepaintBoundary)
                  .toImage();
          try {
            final data = await rendered.toByteData(
              format: ui.ImageByteFormat.png,
            );
            final file = File(
              'artifacts/reports/verification/android-local-enrollment/ui-$layout-${brightness.name}.png',
            );
            await file.parent.create(recursive: true);
            await file.writeAsBytes(data!.buffer.asUint8List());
          } finally {
            rendered.dispose();
          }
        });
        // Footer and body remain independently reachable even with the keyboard.
        await tester.ensureVisible(choice());
        await tester.pumpAndSettle();
        await tester.tap(choice());
        await tester.pumpAndSettle();
        expect(controller.scopeSaves, 0);
        expect(tester.takeException(), isNull);
        await open(
          tester,
          LocalController(),
          brightness: brightness,
          boundary: boundary,
        );
        expect(find.byType(TextFormField), findsNothing);
        expect(find.text('关联 GlobalSend'), findsOneWidget);
        expect(find.text('同机加入'), findsNothing);
        await tester.runAsync(() async {
          final rendered =
              await (boundary.currentContext!.findRenderObject()
                      as RenderRepaintBoundary)
                  .toImage();
          try {
            final data = await rendered.toByteData(
              format: ui.ImageByteFormat.png,
            );
            final outputFile = File(
              'artifacts/reports/verification/android-local-enrollment/ui-join-$layout-${brightness.name}.png',
            );
            await outputFile.parent.create(recursive: true);
            await outputFile.writeAsBytes(data!.buffer.asUint8List());
          } finally {
            rendered.dispose();
          }
        });
      });
    }
  }
}
