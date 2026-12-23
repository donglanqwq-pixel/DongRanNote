import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/common.dart';
import 'package:lightweight_notes/ui/note_menu.dart';

import 'support/font_fixtures.dart';

void main() {
  for (final width in [320.0, 1100.0]) {
    for (final dark in [false, true]) {
      for (final long in [false, true]) {
        testWidgets(
          'shared notice wraps content width=$width dark=$dark long=$long',
          (tester) async {
            tester.view.physicalSize = Size(width, 740);
            tester.view.devicePixelRatio = 1;
            addTearDown(tester.view.reset);
            await tester.runAsync(
              () => loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf'),
            );
            final message = long
                ? List.filled(30, 'Save error: please retry.').join(' ')
                : 'Copied';
            final boundary = GlobalKey();
            await tester.pumpWidget(
              RepaintBoundary(
                key: boundary,
                child: MaterialApp(
                  debugShowCheckedModeBanner: false,
                  theme: buildNoteTheme(
                    dark ? Brightness.dark : Brightness.light,
                  ),
                  builder: (_, child) => MediaQuery(
                    data: MediaQueryData(
                      size: Size(width, 740),
                      padding: const EdgeInsets.fromLTRB(8, 44, 8, 34),
                      viewInsets: const EdgeInsets.only(bottom: 120),
                      textScaler: const TextScaler.linear(2),
                    ),
                    child: child!,
                  ),
                  home: Builder(
                    builder: (context) => Scaffold(
                      body: Center(
                        child: TextButton(
                          onPressed: () => showNotice(context, message),
                          child: const Text('Show'),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
            await tester.tap(find.text('Show'));
            await tester.pumpAndSettle();
            await tester.pump(const Duration(milliseconds: 180));
            final surface = find.byKey(const ValueKey('note-notice-surface'));
            expect(surface, findsOneWidget);
            expect(tester.widget<NoteGlassSurface>(surface).radius, 14);
            expect(
              find.descendant(
                of: surface,
                matching: find.byType(BackdropFilter),
              ),
              findsOneWidget,
            );
            final rect = tester.getRect(surface);
            expect(rect.width, lessThanOrEqualTo(width - 48 + .01));
            expect(rect.height, lessThanOrEqualTo(240.01));
            expect(rect.left, greaterThanOrEqualTo(8));
            expect(rect.right, lessThanOrEqualTo(width - 8));
            if (!long) expect(rect.width, lessThan(250));
            final snackbar = tester.widget<SnackBar>(find.byType(SnackBar));
            expect(snackbar.backgroundColor, Colors.transparent);
            expect(snackbar.elevation, 0);
            expect(tester.takeException(), isNull);
            if (width == 320) {
              await tester.runAsync(() async {
                final render =
                    boundary.currentContext!.findRenderObject()
                        as RenderRepaintBoundary;
                final image = await render.toImage();
                final pixels = await image.toByteData(
                  format: ui.ImageByteFormat.rawRgba,
                );
                final jpg = img.encodeJpg(
                  img.Image.fromBytes(
                    width: image.width,
                    height: image.height,
                    bytes: pixels!.buffer,
                    numChannels: 4,
                  ),
                  quality: 85,
                );
                image.dispose();
                final file = File(
                  'artifacts/reports/verification/latest-clipboard-20261116/notice-320-${dark ? 'dark' : 'light'}-${long ? 'long' : 'short'}.jpg',
                );
                await file.parent.create(recursive: true);
                await file.writeAsBytes(jpg);
              });
            }
            await tester.pumpWidget(const SizedBox.shrink());
          },
        );
      }
    }
  }

  testWidgets('notice uses intermediate ordinary entry and exit frames', (
    tester,
  ) async {
    late BuildContext host;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            host = context;
            return const Scaffold(body: SizedBox.expand());
          },
        ),
      ),
    );
    showNotice(host, 'Copied');
    await tester.pump();
    Animation<double> animation() =>
        tester.widget<SnackBar>(find.byType(SnackBar)).animation!;
    expect(animation().value, 0);
    await tester.pump(const Duration(milliseconds: 90));
    expect(animation().value, allOf(greaterThan(0), lessThan(1)));
    await tester.pump(const Duration(milliseconds: 90));
    expect(animation().value, 1);
    await tester.pump(const Duration(milliseconds: 180));
    ScaffoldMessenger.of(host).hideCurrentSnackBar();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(animation().value, allOf(greaterThan(0), lessThan(1)));
    await tester.pump(const Duration(milliseconds: 60));
    expect(animation().value, closeTo(0, 1e-6));
    await tester.pump(const Duration(milliseconds: 1));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('note-notice-surface')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('notice keeps its surface until dismissal animation completes', (
    tester,
  ) async {
    late BuildContext host;
    await tester.pumpWidget(
      MaterialApp(
        builder: (_, child) => MediaQuery(
          data: const MediaQueryData(size: Size(800, 600)),
          child: child!,
        ),
        home: Builder(
          builder: (context) {
            host = context;
            return const Scaffold(body: SizedBox.expand());
          },
        ),
      ),
    );
    showNotice(host, 'Copied');
    await tester.pump();
    expect(find.byKey(const ValueKey('note-notice-surface')), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 180));
    ScaffoldMessenger.of(host).hideCurrentSnackBar();
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('note-notice-surface')), findsNothing);
    expect(tester.takeException(), isNull);
  });
  testWidgets('modal notices stay above route and replace previous message', (
    tester,
  ) async {
    late BuildContext modal;
    await tester.pumpWidget(
      MaterialApp(
        builder: (_, child) => MediaQuery(
          data: const MediaQueryData(size: Size(800, 600)),
          child: child!,
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (context) {
                  modal = context;
                  return const Dialog(child: SizedBox(width: 300, height: 200));
                },
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    showNotice(modal, 'First');
    await tester.pump();
    expect(find.byType(SnackBar), findsNothing);
    expect(find.text('First'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 180));
    final surface = find.byKey(const ValueKey('note-notice-surface'));
    final fade = tester.widget<FadeTransition>(
      find.ancestor(of: surface, matching: find.byType(FadeTransition)).first,
    );
    expect(fade.opacity.value, 1);
    showNotice(modal, 'Second');
    await tester.pump();
    expect(find.text('First'), findsNothing);
    expect(find.text('Second'), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pump();
    expect(surface, findsNothing);
    expect(tester.takeException(), isNull);
  });
}
