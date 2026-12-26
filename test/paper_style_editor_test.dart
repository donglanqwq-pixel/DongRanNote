import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/ui/paper_style_controls.dart';

void main() {
  testWidgets('direction swap uses draft size once and remains undoable', (
    tester,
  ) async {
    final editor = EditorController(
      Notebook(
        id: 'paper',
        title: '纸张',
        pages: [NotePage(id: 'page', width: 595, height: 842)],
      ),
    );
    addTearDown(editor.dispose);
    var applications = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: SizedBox(
              width: 340,
              child: ListenableBuilder(
                listenable: editor,
                builder: (context, _) => PaperStyleControls(
                  value: PaperStyle.fromPage(editor.page),
                  onChanged: (_) async => false,
                  onResize: (next) async {
                    applications++;
                    editor.applyPaperStyle(
                      next,
                      scope: PaperStyleScope.currentPage,
                      resizeOnly: true,
                    );
                    return true;
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final width = find.byKey(const ValueKey('paper-width'));
    final height = find.byKey(const ValueKey('paper-height'));
    String input(Finder field) =>
        tester.widget<TextField>(field).controller!.text;
    await tester.enterText(width, '700');
    await tester.enterText(height, '900');
    await tester.tap(find.byTooltip('交换纸张方向'));
    await tester.pumpAndSettle();
    expect(applications, 1);
    expect([editor.page.width, editor.page.height], [900, 700]);
    expect([input(width), input(height)], ['900', '700']);
    editor.undo();
    await tester.pumpAndSettle();
    expect([editor.page.width, editor.page.height], [595, 842]);
    expect(editor.canUndo, isFalse);

    for (final invalid in ['10', 'NaN', 'Infinity', '20001', '无效']) {
      await tester.enterText(width, invalid);
      await tester.enterText(height, '900');
      await tester.tap(find.byTooltip('交换纸张方向'));
      await tester.pumpAndSettle();
      expect(applications, 1);
      expect([editor.page.width, editor.page.height], [595, 842]);
      expect([input(width), input(height)], [invalid, '900']);
      expect(find.text('尺寸须为 30–20000 pt'), findsOneWidget);
    }
    await tester.enterText(width, '700');
    await tester.tap(find.byTooltip('交换纸张方向'));
    await tester.pumpAndSettle();
    expect(applications, 2);
    expect([editor.page.width, editor.page.height], [900, 700]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('paper style template menu and custom size remain editable', (
    tester,
  ) async {
    var value = PaperStyle(
      width: 800,
      height: 600,
      kind: BackgroundKind.grid,
      color: 0xffeee8f0,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: SizedBox(
              width: 340,
              child: StatefulBuilder(
                builder: (context, setState) => PaperStyleControls(
                  value: value,
                  onChanged: (next) async {
                    setState(() => value = next);
                    return true;
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('paper-kind-menu')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('card-menu-items')), findsOneWidget);
    await tester.tap(find.text('点阵').last);
    await tester.pumpAndSettle();
    expect(value.kind, BackgroundKind.dots);
    expect(value.color, 0xffeee8f0);
    expect(value.width, 800);
    expect(value.height, 600);

    final width = find.byKey(const ValueKey('paper-width'));
    final height = find.byKey(const ValueKey('paper-height'));
    await tester.enterText(width, '10');
    await tester.tap(find.text('应用尺寸'));
    await tester.pumpAndSettle();
    expect(find.text('尺寸须为 30–20000 pt'), findsOneWidget);
    expect(value.width, 800);
    expect(value.height, 600);

    await tester.enterText(width, '200');
    await tester.enterText(height, '300');
    await tester.tap(find.text('应用尺寸'));
    await tester.pumpAndSettle();
    expect(value.width, 200);
    expect(value.height, 300);
    expect(value.kind, BackgroundKind.dots);
    expect(value.color, 0xffeee8f0);
    expect(find.text('尺寸须为 30–20000 pt'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
