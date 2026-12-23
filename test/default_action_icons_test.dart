import 'support/font_fixtures.dart';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:lightweight_notes/ui/app_theme.dart';

void main() {
  for (final brightness in Brightness.values) {
    testWidgets(
      'default actions and license back use Lucide ${brightness.name}',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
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
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildNoteTheme(brightness),
              builder: (_, child) => MediaQuery(
                data: const MediaQueryData(
                  size: Size(390, 844),
                  padding: EdgeInsets.only(top: 24, bottom: 20),
                  textScaler: TextScaler.linear(1.6),
                ),
                child: child!,
              ),
              home: Builder(
                builder: (context) => Scaffold(
                  appBar: AppBar(title: const Text('导航操作')),
                  body: Column(
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          BackButton(onPressed: () {}),
                          CloseButton(onPressed: () {}),
                          DrawerButton(onPressed: () {}),
                          EndDrawerButton(onPressed: () {}),
                        ],
                      ),
                      TextButton(
                        onPressed: () => showLicensePage(
                          context: context,
                          applicationName: '冬冉Note',
                          applicationVersion: '0.3.2',
                        ),
                        child: const Text('开源许可'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.widgetList<Icon>(find.byType(Icon)).map((v) => v.icon), [
          LucideIcons.arrowLeft,
          LucideIcons.x,
          LucideIcons.menu,
          LucideIcons.menu,
        ]);
        Future<void> capture(String name) => tester.runAsync(() async {
          final image =
              await (boundary.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage();
          final data = await image.toByteData(format: ui.ImageByteFormat.png);
          final file = File(
            'artifacts/reports/verification/default-actions/$name-${brightness.name}.png',
          );
          await file.parent.create(recursive: true);
          await file.writeAsBytes(data!.buffer.asUint8List());
          image.dispose();
        });
        await capture('actions');
        await tester.tap(find.text('开源许可'));
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 200)),
        );
        await tester.pump(const Duration(milliseconds: 300));
        final license = find.byType(LicensePage);
        final back = find
            .descendant(
              of: license,
              matching: find.byIcon(LucideIcons.arrowLeft),
            )
            .hitTestable();
        expect(back, findsOneWidget);
        for (final icon in tester.widgetList<Icon>(
          find.descendant(of: license, matching: find.byType(Icon)),
        )) {
          expect(icon.icon?.fontFamily, LucideIcons.arrowLeft.fontFamily);
          expect(icon.icon?.fontPackage, LucideIcons.arrowLeft.fontPackage);
        }
        expect(tester.takeException(), isNull);
        await capture('licenses');
        await tester.tap(back);
        await tester.pumpAndSettle();
        expect(find.text('导航操作'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
}
