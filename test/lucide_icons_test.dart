import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/interaction.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/brush_popover.dart';
import 'package:lightweight_notes/ui/editor_dialogs.dart';
import 'package:lightweight_notes/ui/tool_properties.dart';
import 'package:lightweight_notes/ui/settings_screen.dart' as screen;
import 'package:lightweight_notes/ui/settings_base.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('tools use semantic Lucide glyphs', () {
    expect(toolIcons[InputTool.pen], LucideIcons.penLine);
    expect(toolIcons[InputTool.eraser], LucideIcons.eraser);
    expect(toolIcons[InputTool.lasso], LucideIcons.lassoSelect);
    expect(toolIcons[InputTool.disabled], LucideIcons.pointerOff);
    expect(toolIcons[InputTool.disabled], isNot(toolIcons[InputTool.move]));
    for (final icon in toolIcons.values) {
      expect(icon.fontPackage, 'lucide_icons_flutter');
      expect(icon.fontFamily, 'Lucide');
    }
  });

  test('Lucide font is bundled for offline rendering', () async {
    final font = await rootBundle.load(
      'packages/lucide_icons_flutter/assets/lucide.ttf',
    );
    expect(font.lengthInBytes, greaterThan(0));
  });

  test('app does not mix explicit Material or Cupertino action glyphs', () {
    for (final file in Directory(
      'lib',
    ).listSync(recursive: true).whereType<File>()) {
      if (!file.path.endsWith('.dart')) continue;
      expect(
        RegExp(r'\b(?:Icons|CupertinoIcons)\.')
            .hasMatch(file.readAsStringSync()),
        isFalse,
        reason: file.path,
      );
    }
  });

  testWidgets('rendered dialog arrows and selected format glyph use Lucide', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1180, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (value) {
            context = value;
            return const Scaffold(body: SizedBox());
          },
        ),
      ),
    );
    void check(String entry, {bool requireIcon = true}) {
      var count = 0;
      for (final icon in tester.widgetList<Icon>(find.byType(Icon))) {
        if (icon.icon == null) continue;
        count++;
        expect(
          icon.icon!.fontPackage,
          'lucide_icons_flutter',
          reason: '$entry: ${icon.icon}',
        );
        expect(icon.icon!.fontFamily, 'Lucide', reason: entry);
      }
      if (requireIcon) expect(count, greaterThan(0), reason: entry);
    }

    for (final entry in <(String, Future<Object?> Function(), bool)>[
      ('text', () => showTextDialog(context), true),
      (
        'export',
        () async {
          await showExportDialog(
            context,
            Notebook.blank(),
            0,
            prepare: (_) async => null,
          );
          return null;
        },
        true,
      ),
    ]) {
      final result = entry.$2();
      await tester.pumpAndSettle();
      check(entry.$1, requireIcon: entry.$3);
      Navigator.of(context).pop();
      await tester.pumpAndSettle();
      expect(await result, isNull);
    }
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BrushProperties(
            initial: const BrushPreset(),
            recentColors: const [],
            onChanged: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final selected = tester.widgetList<ChoiceChip>(find.byType(ChoiceChip)).singleWhere((chip) => chip.selected);
    expect(selected.showCheckmark, isFalse);
    check('brush selected chip', requireIcon: false);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ToolProperties(
            tool: InputTool.eraser,
            settings: const {},
            pencil: InputTool.pen,
            finger: InputTool.eraser,
            onChanged: (_) {},
            onClose: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    check('eraser selected segment');
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'standalone settings back button and all visible selector arrows use Lucide',
    (tester) async {
      tester.view.physicalSize = const Size(1180, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final repository = await LibraryRepository.open(
        store: MemoryKeyValueStore(),
      );
      late BuildContext context;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (value) {
              context = value;
              return const Scaffold(body: SizedBox());
            },
          ),
        ),
      );
      final closed = Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => screen.SettingsScreen(repository: repository),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byIcon(LucideIcons.arrowLeft), findsOneWidget);
      final list = find.byType(ListView).first;
      for (var step = 0; step < 6; step++) {
        for (final icon in tester.widgetList<Icon>(find.byType(Icon))) {
          if (icon.icon == null) continue;
          expect(
            icon.icon!.fontPackage,
            'lucide_icons_flutter',
            reason: 'settings step $step: ${icon.icon}',
          );
        }
        await tester.drag(list, const Offset(0, -550));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();
      await closed;
      await tester.pumpWidget(const SizedBox());
      await repository.close();
    },
  );
}
