import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/platform/browser_fullscreen.dart';
import 'package:lightweight_notes/ui/browser_fullscreen_button.dart';

class FakeFullscreen extends BrowserFullscreen {
  @override
  bool available = true;
  @override
  bool active = false;
  int calls = 0;
  FullscreenResult result = FullscreenResult.changed;
  Completer<FullscreenResult>? delayed;
  @override
  Future<FullscreenResult> toggle() async {
    calls++;
    final answer = delayed == null ? result : await delayed!.future;
    if (answer == FullscreenResult.changed) active = !active;
    notifyListeners();
    return answer;
  }

  void escape() {
    active = false;
    notifyListeners();
  }
}

void main() {
  testWidgets('explicit gesture only; enter exit and external Escape', (
    tester,
  ) async {
    final c = FakeFullscreen();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: BrowserFullscreenButton(controller: c)),
      ),
    );
    expect(c.calls, 0);
    await tester.tap(find.byTooltip('全屏'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('退出全屏'), findsOneWidget);
    await tester.tap(find.byTooltip('退出全屏'));
    await tester.pumpAndSettle();
    expect(c.active, false);
    c.active = true;
    c.notifyListeners();
    await tester.pump();
    c.escape();
    await tester.pump();
    expect(find.byTooltip('全屏'), findsOneWidget);
  });
  testWidgets('denied unsupported and no automatic retry', (tester) async {
    final c = FakeFullscreen()..result = FullscreenResult.denied;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: BrowserFullscreenButton(controller: c)),
      ),
    );
    await tester.tap(find.byTooltip('全屏'));
    await tester.pumpAndSettle();
    expect(c.calls, 1);
    expect(find.text('未能进入或退出全屏，可继续使用。'), findsOneWidget);
    c.result = FullscreenResult.unsupported;
    await tester.tap(find.byTooltip('全屏'));
    await tester.pumpAndSettle(const Duration(seconds: 5));
    expect(c.calls, 2);
  });
  testWidgets('pending deduplicates clicks; disposed widget ignores result', (
    tester,
  ) async {
    final c = FakeFullscreen()..delayed = Completer<FullscreenResult>();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: BrowserFullscreenButton(controller: c)),
      ),
    );
    await tester.tap(find.byTooltip('全屏'));
    await tester.pump();
    expect(
      tester.widget<IconButton>(find.byType(IconButton)).onPressed,
      isNull,
    );
    await tester.pumpWidget(const SizedBox());
    c.delayed!.complete(FullscreenResult.denied);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(c.calls, 1);
  });
  testWidgets('late denial does not notify a newer route', (tester) async {
    final c = FakeFullscreen()..delayed = Completer<FullscreenResult>();
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        home: Scaffold(body: BrowserFullscreenButton(controller: c)),
      ),
    );
    await tester.tap(find.byTooltip('全屏'));
    await tester.pump();
    navigator.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('new page')),
      ),
    );
    await tester.pumpAndSettle();
    c.delayed!.complete(FullscreenResult.denied);
    await tester.pumpAndSettle();
    expect(find.text('new page'), findsOneWidget);
    expect(find.text('未能进入或退出全屏，可继续使用。'), findsNothing);
    expect(tester.takeException(), isNull);
  });
  testWidgets('native platform stub has no fullscreen control', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: BrowserFullscreenButton())),
    );
    expect(find.byType(IconButton), findsNothing);
  });
}
