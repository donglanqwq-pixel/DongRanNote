import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/export_service.dart';
import 'package:lightweight_notes/ui/export_preview.dart';
import 'package:lightweight_notes/ui/menu_motion.dart';
import 'package:material_ui/material_ui.dart';

final _png = Uint8List.fromList(img.encodePng(img.Image(width: 2, height: 3)));

Widget _host(
  NotePage page,
  ExportOptions options,
  Future<Uint8List> Function(NotePage, ExportOptions) render,
) => MaterialApp(
  home: Scaffold(
    body: Center(
      child: SizedBox(
        width: 300,
        child: MediaQuery(
          data: const MediaQueryData(),
          child: ExportPreview(page: page, options: options, render: render),
        ),
      ),
    ),
  ),
);

Future<void> _finishDecode(WidgetTester tester) async {
  await tester.pump();
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 30)),
  );
  await tester.pump();
}

void _expectExitIsIsolated(WidgetTester tester, Finder content) {
  expect(content, findsOneWidget);
  final interaction = find.ancestor(
    of: content,
    matching: find.byType(NoteMotionInteraction),
  );
  expect(interaction, findsOneWidget);
  expect(tester.widget<NoteMotionInteraction>(interaction).enabled, isFalse);
  expect(
    find.ancestor(
      of: content,
      matching: find.byWidgetPredicate(
        (widget) => widget is IgnorePointer && widget.ignoring,
      ),
    ),
    findsWidgets,
  );
  expect(
    find.ancestor(
      of: content,
      matching: find.byWidgetPredicate(
        (widget) => widget is ExcludeFocus && widget.excluding,
      ),
    ),
    findsWidgets,
  );
  expect(
    find.ancestor(
      of: content,
      matching: find.byWidgetPredicate(
        (widget) => widget is ExcludeSemantics && widget.excluding,
      ),
    ),
    findsWidgets,
  );
}

void main() {
  testWidgets(
    'debounces rapid changes and renders only latest pending request',
    (tester) async {
      final page = NotePage(id: 'preview');
      final calls = <ExportOptions>[];
      final flights = <Completer<Uint8List>>[];
      Future<Uint8List> render(NotePage page, ExportOptions options) {
        calls.add(options);
        final flight = Completer<Uint8List>();
        flights.add(flight);
        return flight.future;
      }

      await tester.pumpWidget(_host(page, const ExportOptions(), render));
      await tester.pump(const Duration(milliseconds: 149));
      expect(calls, isEmpty);
      await tester.pump(const Duration(milliseconds: 1));
      expect(calls, hasLength(1));
      await tester.pumpWidget(
        _host(page, const ExportOptions(paperTheme: PaperTheme.light), render),
      );
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpWidget(
        _host(page, const ExportOptions(paperTheme: PaperTheme.dark), render),
      );
      await tester.pump(const Duration(milliseconds: 150));
      expect(calls, hasLength(1));
      flights.first.complete(_png);
      await tester.pump();
      expect(calls, hasLength(2));
      expect(calls.last.paperTheme, PaperTheme.dark);
      // The late initial result must never be published, even briefly.
      expect(find.byType(Image), findsNothing);
      flights.last.complete(_png);
      await _finishDecode(tester);
      expect(find.byType(Image), findsOneWidget);
      final image = tester.widget<Image>(find.byType(Image));
      expect(image.gaplessPlayback, isTrue);
      expect(image.semanticLabel, '导出预览');
    },
  );

  testWidgets('equal options do not rerender; page identity does', (
    tester,
  ) async {
    final page = NotePage(id: 'preview');
    var calls = 0;
    Future<Uint8List> render(NotePage page, ExportOptions options) async {
      calls++;
      return _png;
    }

    await tester.pumpWidget(_host(page, ExportOptions(), render));
    await tester.pump(const Duration(milliseconds: 150));
    await _finishDecode(tester);
    await tester.pumpWidget(_host(page, ExportOptions(), render));
    await tester.pump(const Duration(milliseconds: 200));
    expect(calls, 1);
    await tester.pumpWidget(_host(page.copyWith(), ExportOptions(), render));
    await tester.pump(const Duration(milliseconds: 150));
    await _finishDecode(tester);
    expect(calls, 2);
  });

  testWidgets('keeps previous image while updating and bounds paper geometry', (
    tester,
  ) async {
    final page = NotePage(id: 'preview', width: 600, height: 900);
    final next = Completer<Uint8List>();
    var calls = 0;
    Future<Uint8List> render(NotePage page, ExportOptions options) {
      calls++;
      return calls == 1 ? Future.value(_png) : next.future;
    }

    await tester.pumpWidget(_host(page, const ExportOptions(), render));
    await tester.pump(const Duration(milliseconds: 150));
    await _finishDecode(tester);
    final size = tester.getSize(find.byType(Image));
    expect(size.height, 220);
    expect(size.width / size.height, closeTo(600 / 900, .001));
    await tester.pumpWidget(
      _host(page, const ExportOptions(adaptInkLightness: false), render),
    );
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.byType(Image), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    next.complete(_png);
    await _finishDecode(tester);
    final loading = find.ancestor(
      of: find.byType(CircularProgressIndicator),
      matching: find.byType(NotePresence),
    );
    for (
      var frame = 0;
      frame < 30 && tester.widget<NotePresence>(loading).visible;
      frame++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 2)),
      );
      await tester.pump();
    }
    expect(tester.widget<NotePresence>(loading).visible, isFalse);
    // The busy overlay stays painted, but immediately leaves input and focus.
    _expectExitIsIsolated(tester, find.byType(CircularProgressIndicator));
    // reverse() was scheduled during the decode-result build. Establish its
    // first ticker frame before measuring the 220 ms dismissal interval.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));
    final fade = tester.widget<FadeTransition>(
      find.descendant(of: loading, matching: find.byType(FadeTransition)).first,
    );
    expect(fade.opacity.value, 0);
    // The endpoint is already invisible at 220 ms; the following tick releases
    // its retained subtree after AnimationController reports dismissed.
    await tester.pump(const Duration(milliseconds: 1));
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('reports concrete failure and retries current options', (
    tester,
  ) async {
    final page = NotePage(id: 'preview');
    var calls = 0;
    Future<Uint8List> render(NotePage page, ExportOptions options) async {
      calls++;
      if (calls == 1) throw StateError('PDF 底稿不可用');
      return _png;
    }

    await tester.pumpWidget(_host(page, const ExportOptions(), render));
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.textContaining('PDF 底稿不可用'), findsOneWidget);
    final retry = find.byTooltip('重试预览');
    await tester.tap(retry);
    await tester.pump();
    _expectExitIsIsolated(tester, find.textContaining('PDF 底稿不可用'));
    expect(retry.hitTestable(), findsNothing);
    expect(Focus.of(tester.element(retry)).canRequestFocus, isFalse);
    await tester.pump(const Duration(milliseconds: 150));
    await _finishDecode(tester);
    expect(calls, 2);
    await tester.pump(const Duration(milliseconds: 220));
    expect(find.textContaining('PDF 底稿不可用'), findsNothing);
    expect(find.byType(Image), findsOneWidget);
  });

  testWidgets('dispose cancels debounce and ignores in-flight completion', (
    tester,
  ) async {
    final page = NotePage(id: 'preview');
    final flight = Completer<Uint8List>();
    var calls = 0;
    Future<Uint8List> render(NotePage page, ExportOptions options) {
      calls++;
      return flight.future;
    }

    await tester.pumpWidget(_host(page, const ExportOptions(), render));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 200));
    expect(calls, 0);
    await tester.pumpWidget(_host(page, const ExportOptions(), render));
    await tester.pump(const Duration(milliseconds: 150));
    expect(calls, 1);
    await tester.pumpWidget(const SizedBox());
    flight.completeError(StateError('late failure'));
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  {
    testWidgets('replacement fades and retains outgoing image cache', (
      tester,
    ) async {
      final page = NotePage(id: 'preview');
      final replacement = Uint8List.fromList(_png);
      final next = Completer<Uint8List>();
      var calls = 0;
      Future<Uint8List> render(NotePage page, ExportOptions options) {
        calls++;
        return calls == 1 ? Future.value(_png) : next.future;
      }

      Widget host(ExportOptions options) => _host(page, options, render);

      await tester.pumpWidget(host(const ExportOptions()));
      await tester.pump(const Duration(milliseconds: 150));
      await _finishDecode(tester);
      await tester.pump(const Duration(milliseconds: 120));
      final initialKey = tester
          .widget<NoteContentTransition>(find.byType(NoteContentTransition))
          .child
          .key;
      await tester.pumpWidget(host(ExportOptions()));
      expect(
        tester
            .widget<NoteContentTransition>(find.byType(NoteContentTransition))
            .child
            .key,
        initialKey,
      );
      expect(calls, 1);
      await tester.pumpWidget(
        host(const ExportOptions(paperTheme: PaperTheme.dark)),
      );
      await tester.pump(const Duration(milliseconds: 150));
      expect(find.byType(Image), findsOneWidget);
      expect(
        tester
            .widget<NoteContentTransition>(find.byType(NoteContentTransition))
            .duration,
        const Duration(milliseconds: 120),
      );
      next.complete(replacement);
      await _finishDecode(tester);
      {
        expect(find.byType(Image), findsNWidgets(2));
        expect(
          tester.binding.imageCache.containsKey(MemoryImage(_png)),
          isTrue,
        );
        await tester.pump(const Duration(milliseconds: 60));
        final fades = tester.widgetList<FadeTransition>(
          find.descendant(
            of: find.byType(NoteContentTransition),
            matching: find.byType(FadeTransition),
          ),
        );
        expect(
          fades.where(
            (fade) => fade.opacity.value > 0 && fade.opacity.value < 1,
          ),
          hasLength(2),
        );
        expect(
          tester.getSize(find.byType(NoteContentTransition)).height,
          closeTo(220, 1e-6),
        );
        // Cross the 120 ms boundary rather than relying on exact-double time.
        await tester.pump(const Duration(milliseconds: 61));
        await tester.pump();
        expect(find.byType(Image), findsOneWidget);
        expect(
          tester.binding.imageCache.containsKey(MemoryImage(_png)),
          isFalse,
        );
      }
      expect(
        identical(
          (tester.widget<Image>(find.byType(Image)).image as MemoryImage).bytes,
          replacement,
        ),
        isTrue,
      );
    });
  }

  testWidgets('all appearance fields invalidate the preview', (tester) async {
    final page = NotePage(id: 'preview');
    var calls = 0;
    Future<Uint8List> render(NotePage page, ExportOptions options) async {
      calls++;
      return _png;
    }

    final variants = [
      const ExportOptions(format: ExportFormat.png),
      const ExportOptions(includeBackground: false),
      const ExportOptions(scale: 3),
      const ExportOptions(quality: 80),
      const ExportOptions(watermark: true),
      const ExportOptions(watermarkText: 'sample'),
      const ExportOptions(watermarkSize: 14),
      const ExportOptions(watermarkMargin: 20),
      const ExportOptions(watermarkOpacity: .5),
      const ExportOptions(paperTheme: PaperTheme.dark),
      const ExportOptions(adaptInkLightness: false),
      const ExportOptions(adjustPdfBackground: true),
    ];
    for (final options in variants) {
      await tester.pumpWidget(_host(page, const ExportOptions(), render));
      await tester.pump(const Duration(milliseconds: 150));
      await _finishDecode(tester);
      final before = calls;
      await tester.pumpWidget(_host(page, options, render));
      await tester.pump(const Duration(milliseconds: 150));
      await _finishDecode(tester);
      expect(calls, before + 1);
    }
  });
}
