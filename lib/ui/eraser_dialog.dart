import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'note_dialog_route.dart';
import 'note_dialog.dart';
import 'setting_choice.dart';

/// Shares the existing settings keys with the input settings screen.
Future<Map<String, dynamic>?> showEraserDialog(
  BuildContext context,
  Map<String, dynamic> settings,
) => showNoteDialog<Map<String, dynamic>>(
  context: context,
  builder: (_) => _EraserDialog(settings),
);

class _EraserDialog extends StatefulWidget {
  const _EraserDialog(this.settings);
  final Map<String, dynamic> settings;

  @override
  State<_EraserDialog> createState() => _EraserDialogState();
}

class _EraserDialogState extends State<_EraserDialog> {
  late String mode = widget.settings['eraserMode'] as String? ?? 'partial';
  late double radius = (widget.settings['eraserRadius'] as num? ?? 9)
      .toDouble();
  // Imported valid settings may extend beyond the usual 2–60 slider range.
  // Opening/applying this panel must not silently clamp their existing value.
  late final minimum = math.min(2.0, radius);
  late final maximum = math.max(60.0, radius);

  @override
  Widget build(BuildContext context) => NoteDialog(
    title: '橡皮擦设置',
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingChoice<String>(
          label: '擦除方式',
          valueLabel: mode == 'partial' ? '局部擦除' : '整笔擦除',
          padding: EdgeInsets.zero,
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'partial', child: Text('局部擦除')),
            PopupMenuItem(value: 'whole', child: Text('整笔擦除')),
          ],
          onSelected: (value) => setState(() => mode = value),
        ),
        const SizedBox(height: 20),
        Text(
          '半径 ${radius == radius.roundToDouble() ? radius.toInt() : radius.toStringAsFixed(1)}',
        ),
        Slider(
          value: radius,
          min: minimum,
          max: maximum,
          label: radius.toStringAsFixed(1),
          semanticFormatterCallback: (value) =>
              '半径 ${value.toStringAsFixed(1)}',
          onChanged: (value) => setState(() => radius = value),
        ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, {
          'eraserMode': mode,
          'eraserRadius': radius,
        }),
        child: const Text('应用'),
      ),
    ],
  );
}
