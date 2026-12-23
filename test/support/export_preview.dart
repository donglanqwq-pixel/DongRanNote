import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/ui/export_preview.dart';
import 'package:material_ui/material_ui.dart';

/// Lets the renderer and image decoder complete outside the widget fake clock.
Future<void> settleExportPreview(WidgetTester tester) async {
  final preview = find.byType(ExportPreview);
  final loading = find.descendant(
    of: preview,
    matching: find.byType(CircularProgressIndicator),
  );
  // First paint starts the debounce timer and attaches the preview to its host.
  await tester.pump();
  final strip = find.byType(ExportPreviewStrip);
  expect(strip, findsOneWidget);
  final gallery = tester.widget<ExportPreviewStrip>(strip);
  if (gallery.pages.isEmpty) {
    expect(preview, findsNothing);
    expect(find.text(gallery.emptyMessage), findsOneWidget);
    await tester.pumpAndSettle();
    return;
  }
  for (var i = 0; i < 150; i++) {
    await tester.pump(const Duration(milliseconds: 20));
    if (preview.evaluate().isNotEmpty && loading.evaluate().isEmpty) break;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
  }
  expect(preview, findsWidgets);
  expect(loading, findsNothing);
  expect(find.byTooltip('重试预览'), findsNothing);
  await tester.pumpAndSettle();
  expect(
    find.descendant(of: preview, matching: find.byType(Image)),
    findsWidgets,
  );
}
