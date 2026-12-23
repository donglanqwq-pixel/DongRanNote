import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/ui/app_theme.dart';
import 'package:lightweight_notes/ui/note_busy_overlay.dart';
import 'package:lightweight_notes/ui/note_menu.dart';

import 'support/font_fixtures.dart';

typedef BusyState = ({bool visible, double? progress, String? label});
const _hidden = (visible: false, progress: 0.4, label: 'Saving notes');
final _surface = find.byType(NoteGlassSurface);
final _overlay = find.byType(NoteBusyOverlay);

double _alpha(WidgetTester tester) => tester
    .widget<Opacity>(
      find.ancestor(of: _surface, matching: find.byType(Opacity)),
    )
    .opacity;

Future<void> _mount(
  WidgetTester tester,
  ValueNotifier<BusyState> state, {
  Size size = const Size(390, 360),
  Brightness brightness = Brightness.light,
  GlobalKey? capture,
  VoidCallback? onTap,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildNoteTheme(brightness),
      home: ValueListenableBuilder<BusyState>(
        valueListenable: state,
        builder: (context, value, _) => MediaQuery(
          data: MediaQueryData(
            size: size,
            padding: const EdgeInsets.fromLTRB(12, 44, 12, 34),
            textScaler: TextScaler.linear(2),
          ),
          child: RepaintBoundary(
            key: capture,
            child: Scaffold(
              body: Stack(
                children: [
                  Positioned.fill(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: onTap,
                      child: const Center(child: Text('Notes')),
                    ),
                  ),
                  Positioned.fill(
                    child: NoteBusyOverlay(
                      visible: value.visible,
                      progress: value.progress,
                      label: value.label,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

Future<void> _capture(WidgetTester tester, GlobalKey key, String name) async {
  await tester.runAsync(() async {
    final boundary =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 1);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    final encoded = img.Image.fromBytes(
      width: image.width,
      height: image.height,
      bytes: bytes!.buffer,
      bytesOffset: bytes.offsetInBytes,
      numChannels: 4,
    );
    final file = File(
      'artifacts/reports/verification/flow-motion-audit-20261116/busy-overlay-$name.jpg',
    );
    await file.parent.create(recursive: true);
    await file.writeAsBytes(img.encodeJpg(encoded, quality: 85));
    image.dispose();
  });
}

void main() {
  testWidgets(
    'enter/exit alpha, retained content, progress updates and fast reversal',
    (tester) async {
      final state = ValueNotifier<BusyState>(_hidden);
      addTearDown(state.dispose);
      await _mount(tester, state);
      expect(_surface, findsNothing);
      state.value = (visible: true, progress: 0.4, label: 'Saving notes');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      final entering = _alpha(tester);
      expect(entering, inExclusiveRange(0, 1));
      state.value = (visible: true, progress: 0.8, label: 'Saving notes');
      await tester.pump();
      expect(
        _alpha(tester),
        entering,
        reason: 'progress must not restart the entrance',
      );
      expect(
        tester
            .widget<CircularProgressIndicator>(
              find.byType(CircularProgressIndicator),
            )
            .value,
        0.8,
      );
      await tester.pump(const Duration(milliseconds: 120));
      expect(_alpha(tester), 1);
      state.value = (visible: false, progress: null, label: null);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      expect(_alpha(tester), inExclusiveRange(0, 1));
      expect(find.text('Saving notes'), findsOneWidget);
      expect(
        tester
            .widget<CircularProgressIndicator>(
              find.byType(CircularProgressIndicator),
            )
            .value,
        0.8,
      );
      state.value = (visible: true, progress: 0.2, label: 'Importing');
      await tester.pump();
      expect(_surface, findsOneWidget);
      expect(find.text('Saving notes'), findsNothing);
      await tester.pump(const Duration(milliseconds: 180));
      expect(_surface, findsOneWidget);
      expect(_alpha(tester), 1);
      state.value = _hidden;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 121));
      expect(_surface, findsNothing);
      expect(find.text('Importing'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a loader already painted for one frame fades from that alpha', (
    tester,
  ) async {
    final state = ValueNotifier<BusyState>(_hidden);
    addTearDown(state.dispose);
    await _mount(tester, state);
    state.value = (visible: true, progress: null, label: 'Opening');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    final painted = _alpha(tester);
    expect(painted, inExclusiveRange(0, 1));
    state.value = _hidden;
    await tester.pump();
    expect(_alpha(tester), painted);
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      final alpha = _alpha(tester);
      expect(alpha, greaterThan(0));
      expect(alpha, lessThan(painted));
    }
    await tester.pump(const Duration(milliseconds: 25));
    expect(_surface, findsNothing);
  });

  testWidgets(
    'exiting overlay releases pointers, focus and semantics immediately',
    (tester) async {
      final semantics = tester.ensureSemantics();
      var taps = 0;
      final state = ValueNotifier<BusyState>((
        visible: true,
        progress: 0.4,
        label: 'Busy status',
      ));
      addTearDown(state.dispose);
      await _mount(tester, state, onTap: () => taps++);
      await tester.pump(const Duration(milliseconds: 180));
      await tester.tapAt(const Offset(25, 100));
      expect(taps, 0);
      expect(find.semantics.byLabel('Busy status'), findsOneWidget);
      state.value = _hidden;
      await tester.pump();
      expect(_surface, findsOneWidget);
      final focus = tester.widget<ExcludeFocus>(
        find.descendant(of: _overlay, matching: find.byType(ExcludeFocus)),
      );
      expect(focus.excluding, isTrue);
      expect(find.semantics.byLabel('Busy status'), findsNothing);
      await tester.tapAt(const Offset(25, 100));
      expect(taps, 1);
      await tester.pump(const Duration(milliseconds: 121));
      expect(_surface, findsNothing);
      await tester.tapAt(const Offset(25, 100));
      expect(taps, 2);
      semantics.dispose();
    },
  );

  for (final width in [390.0, 1100.0]) {
    for (final brightness in Brightness.values) {
      testWidgets('busy frames width=$width $brightness large text safe area', (
        tester,
      ) async {
        await tester.runAsync(() async {
          await (FontLoader('NotoSansSC')..addFont(
                loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf'),
              ))
              .load();
        });
        final state = ValueNotifier<BusyState>(_hidden);
        addTearDown(state.dispose);
        final capture = GlobalKey();
        await _mount(
          tester,
          state,
          size: Size(width, 360),
          brightness: brightness,
          capture: capture,
        );
        final name = '${width.toInt()}-${brightness.name}';
        state.value = (visible: true, progress: 0.6, label: '正在保存笔记与页面中的全部内容');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        await _capture(tester, capture, '$name-enter-60');
        await tester.pump(const Duration(milliseconds: 120));
        final rect = tester.getRect(_surface);
        expect(rect.left, greaterThanOrEqualTo(28));
        expect(rect.right, lessThanOrEqualTo(width - 28));
        expect(rect.top, greaterThanOrEqualTo(60));
        expect(rect.bottom, lessThanOrEqualTo(310));
        expect(tester.widget<NoteGlassSurface>(_surface).radius, 26);
        expect(
          tester
              .widget<CircularProgressIndicator>(
                find.byType(CircularProgressIndicator),
              )
              .color,
          brightness == Brightness.dark
              ? const Color(0xfff4f6fa)
              : const Color(0xff171b23),
        );
        await _capture(tester, capture, '$name-open');
        state.value = _hidden;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 40));
        await _capture(tester, capture, '$name-exit-40');
        await tester.pump(const Duration(milliseconds: 81));
        expect(_surface, findsNothing);
        expect(tester.takeException(), isNull);
      });
    }
  }
}
