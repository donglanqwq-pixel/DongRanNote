import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/platform/note_sync_controller.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/note_sync_panel.dart';

import 'support/file_account_controller.dart';
import 'support/font_fixtures.dart';

class ProductionEnrollmentController extends FakeFileAccountController {
  int attempts = 0;
  final cancelled = <String>[];
  @override
  bool get supportsIndependentLogin => true;
  @override
  Future<NoteLoginRequest?> beginLogin() async => NoteLoginRequest(
    '01234567-89ab-cdef-0123-456789abcde${++attempts}',
    'https://example.test/gs',
  );
  @override
  Future<bool> pollLogin(String id) async {
    if (attempts == 2) throw StateError('登录请求已过期，请重新登录');
    return false;
  }

  @override
  Future<void> cancelLogin(String id) async {
    cancelled.add(id);
  }

  @override
  bool get supportsLocalEnrollment => noteSyncLocalEnrollmentEnabled;
}

void main() {
  for (final narrow in [false, true]) {
    for (final brightness in Brightness.values) {
      testWidgets(
        'disabled v7 keeps automatic association without manual enrollment ${narrow ? 'narrow' : 'wide'} ${brightness.name}',
        (tester) async {
          expect(noteSyncLocalEnrollmentEnabled, isFalse);
          tester.view.physicalSize = narrow
              ? const Size(390, 844)
              : const Size(1100, 850);
          tester.view.devicePixelRatio = 1;
          tester.view.padding = const FakeViewPadding(
            top: 30,
            bottom: 24,
            left: 8,
            right: 8,
          );
          tester.platformDispatcher.textScaleFactorTestValue = narrow ? 1.5 : 1;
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
          final controller = ProductionEnrollmentController();
          final boundary = GlobalKey();
          await tester.pumpWidget(
            RepaintBoundary(
              key: boundary,
              child: MaterialApp(
                theme: buildNoteTheme(brightness),
                home: Builder(
                  builder: (context) => Scaffold(
                    body: TextButton(
                      onPressed: () => showNoteSyncPanel(context, controller),
                      child: const Text('打开'),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.tap(find.text('打开'));
          await tester.pumpAndSettle();
          expect(find.byType(TextFormField), findsNothing);
          expect(find.text('同机加入'), findsNothing);
          expect(find.text('关联 GlobalSend'), findsOneWidget);
          expect(
            tester
                .widget<FilledButton>(
                  find.byKey(const ValueKey('note-sync-configure')),
                )
                .onPressed,
            isNotNull,
          );
          expect(controller.configurations, 0);
          expect(tester.takeException(), isNull);
          Future<void> shot(String stage) async {
            if (!const bool.fromEnvironment('NOTE_RENDER_EVIDENCE')) return;
            await tester.runAsync(() async {
              final image =
                  await (boundary.currentContext!.findRenderObject()
                          as RenderRepaintBoundary)
                      .toImage();
              try {
                final bytes = await image.toByteData(
                  format: ui.ImageByteFormat.png,
                );
                final folder = await Directory(
                  'build/ui-evidence/local-association',
                ).create(recursive: true);
                await File(
                  '${folder.path}/sdk117-$stage-${narrow ? 'large' : 'normal'}-${brightness.name}.png',
                ).writeAsBytes(bytes!.buffer.asUint8List());
              } finally {
                image.dispose();
              }
            });
          }

          expect(find.text('账号密码登录'), findsOneWidget);
          await shot('start');
          controller.supportsLocalAssociation = false;
          controller.notifyListeners();
          await tester.pumpAndSettle();
          expect(find.text('关联 GlobalSend'), findsNothing);
          expect(find.text('账号密码登录'), findsOneWidget);
          await shot('apple-independent');
          await tester.tap(find.text('扫码登录'));
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('note-login-qr')), findsOneWidget);
          await shot('pair');
          await tester.pump(const Duration(seconds: 3));
          await tester.tap(find.text('取消登录'));
          await tester.pumpAndSettle();
          expect(controller.cancelled, hasLength(1));
          await tester.tap(find.text('扫码登录'));
          await tester.pumpAndSettle();
          await tester.pump(const Duration(seconds: 3));
          await tester.pumpAndSettle();
          expect(find.text('登录请求已过期，请重新登录'), findsOneWidget);
          await tester.tap(find.text('扫码登录'));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('note-sync-back')));
          await tester.pumpAndSettle();
          expect(controller.cancelled.toSet(), hasLength(3));
          await tester.tap(find.text('打开'));
          await tester.pumpAndSettle();
          const launcher = MethodChannel('plugins.flutter.io/url_launcher');
          final messenger =
              TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
          MethodCall? launch;
          messenger.setMockMethodCallHandler(launcher, (call) async {
            launch = call;
            return true;
          });
          addTearDown(() => messenger.setMockMethodCallHandler(launcher, null));
          await tester.tap(find.text('账号密码登录'));
          await tester.pumpAndSettle();
          expect(launch?.method, 'launch');
          expect(
            launch?.arguments['url'],
            'https://example.test/gs/app/#authorize=01234567-89ab-cdef-0123-456789abcde4',
          );
          expect(launch?.arguments['useWebView'], isFalse);
          expect(find.text('等待浏览器授权'), findsOneWidget);
          await shot('browser');
          await tester.tap(find.text('取消登录'));
          await tester.pumpAndSettle();
          expect(controller.cancelled.toSet(), hasLength(4));
          controller.registered = true;
          controller.origin = 'https://example.test/notes';
          controller.notifyListeners();
          await tester.pumpAndSettle();
          await tester.tap(find.byTooltip('连接信息'));
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey('note-sync-local-scope')),
            findsNothing,
          );
          expect(find.text('同机可信应用'), findsNothing);
          expect(controller.configurations, 0);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
}
