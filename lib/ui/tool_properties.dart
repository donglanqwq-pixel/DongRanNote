import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../core/interaction.dart';
import 'note_color_controls.dart' show NoteColorSlider;
import 'note_menu.dart' show NoteGlassSurface;
import 'settings_screen.dart' show toolLabels;
import 'setting_choice.dart';
import 'library_controls.dart';

/// Inline controls only: no modal route and no invented tool parameters.
class ToolProperties extends StatelessWidget {
  const ToolProperties({
    super.key,
    required this.tool,
    required this.settings,
    required this.pencil,
    required this.finger,
    required this.onChanged,
    required this.onClose,
  });
  final InputTool tool, pencil, finger;
  final Map<String, dynamic> settings;
  final ValueChanged<Map<String, dynamic>> onChanged;
  final VoidCallback onClose;
  @override
  Widget build(BuildContext context) {
    final radius = (settings['eraserRadius'] as num? ?? 9).toDouble();
    final foreground = NoteGlassSurface.foregroundOf(context);
    final compactAssignment =
        LibraryControls.phone(context) &&
        (tool == InputTool.lasso || tool == InputTool.move);
    Widget assignment(
      String label,
      String key,
      InputTool value,
      bool allowDisabled,
    ) => Padding(
      padding: EdgeInsets.only(bottom: compactAssignment ? 0 : 8),
      child: SettingChoice<InputTool>(
        label: label,
        valueLabel: toolLabels[value]!,
        currentValue: value,
        menuKey: ValueKey('$key-${value.name}'),
        padding: EdgeInsets.zero,
        itemBuilder: (_) => [
          for (final option in InputTool.values)
            if (allowDisabled || option != InputTool.disabled)
              PopupMenuItem(value: option, child: Text(toolLabels[option]!)),
        ],
        onSelected: (value) => onChanged({key: value.name}),
      ),
    );
    return SingleChildScrollView(
      padding: compactAssignment
          ? const EdgeInsets.fromLTRB(12, 6, 12, 8)
          : const EdgeInsets.fromLTRB(14, 10, 14, 14),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '${toolLabels[tool]}属性',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: foreground,
                  ),
                ),
              ),
              IconButton(
                tooltip: '收起工具属性',
                onPressed: onClose,
                icon: const Icon(LucideIcons.x, size: 18),
              ),
            ],
          ),
          SizedBox(height: compactAssignment ? 0 : 6),
          if (tool == InputTool.eraser) ...[
            SegmentedButton<String>(
              selectedIcon: const Icon(LucideIcons.check, size: 16),
              segments: const [
                ButtonSegment(value: 'partial', label: Text('局部擦除')),
                ButtonSegment(value: 'whole', label: Text('整笔擦除')),
              ],
              selected: {settings['eraserMode'] as String? ?? 'partial'},
              onSelectionChanged: (v) => onChanged({'eraserMode': v.single}),
            ),
            const SizedBox(height: 12),
            NoteColorSlider(
              label: '半径 ${radius.toStringAsFixed(1)}',
              value: radius,
              min: math.min(2, radius),
              max: math.max(60, radius),
              colors: NoteColorSlider.neutralTrack(context),
              onChanged: (v) => onChanged({'eraserRadius': v}),
            ),
          ] else ...[
            assignment('Pencil / 鼠标', 'pencilTool', pencil, false),
            assignment('单指工具', 'fingerTool', finger, true),
          ],
        ],
      ),
    );
  }
}
