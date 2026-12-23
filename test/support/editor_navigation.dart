import 'package:flutter_test/flutter_test.dart';

/// The library return command lives in the expanded secondary toolbar.
Future<void> tapReturnToLibrary(WidgetTester tester) async {
  await tester.pumpAndSettle();
  final back = find.byTooltip('返回笔记库');
  if (back.evaluate().isEmpty) {
    final more = find.byTooltip('更多工具');
    await tester.ensureVisible(more);
    await tester.pumpAndSettle();
    await tester.tap(more);
    await tester.pumpAndSettle();
  }
  await tester.ensureVisible(back);
  await tester.pumpAndSettle();
  await tester.tap(back);
}
