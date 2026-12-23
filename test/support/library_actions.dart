import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/ui/library_selection_summary.dart';

Finder librarySelectionCounts(int notes, int folders) => find.byWidgetPredicate(
  (widget) =>
      widget is LibrarySelectionSummary &&
      widget.notes == notes &&
      widget.folders == folders,
  description: 'library selection counts: $notes notes, $folders folders',
);

Future<void> tapHoveredLibraryMenu(WidgetTester tester, Finder menu) async {
  final pointer = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await pointer.addPointer(location: tester.getCenter(menu));
  await tester.pumpAndSettle();
  await tester.tap(menu, kind: PointerDeviceKind.mouse);
  await pointer.removePointer();
  await tester.pumpAndSettle();
}

/// Open a grid item's context menu from the explicitly supplied whole card.
Future<void> openLibraryCardMenu(WidgetTester tester, Finder card) async {
  await tester.tap(
    card,
    kind: PointerDeviceKind.mouse,
    buttons: kSecondaryMouseButton,
  );
  await tester.pumpAndSettle();
}
