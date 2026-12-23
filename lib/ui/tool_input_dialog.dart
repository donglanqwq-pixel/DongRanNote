import 'package:material_ui/material_ui.dart';

import '../core/interaction.dart';
import 'note_dialog_route.dart';
import 'note_dialog.dart';
import 'setting_choice.dart';
import 'settings_base.dart' show toolLabels;

class ToolInputChoice {
  const ToolInputChoice(this.pencil, this.finger);
  final InputTool pencil;
  final InputTool finger;
}

/// Configures existing input assignments, without inventing lasso parameters.
Future<ToolInputChoice?> showToolInputDialog(
  BuildContext context, {
  required InputTool pencil,
  required InputTool finger,
}) => showNoteDialog<ToolInputChoice>(
  context: context,
  builder: (_) => _ToolInputDialog(pencil: pencil, finger: finger),
);

class _ToolInputDialog extends StatefulWidget {
  const _ToolInputDialog({required this.pencil, required this.finger});
  final InputTool pencil;
  final InputTool finger;

  @override
  State<_ToolInputDialog> createState() => _ToolInputDialogState();
}

class _ToolInputDialogState extends State<_ToolInputDialog> {
  late InputTool pencil = widget.pencil;
  late InputTool finger = widget.finger;

  Widget choice(
    String label,
    InputTool value,
    ValueChanged<InputTool> change, {
    bool allowDisabled = true,
  }) => SettingChoice<InputTool>(
    label: label,
    valueLabel: toolLabels[value]!,
    menuKey: ValueKey(label),
    padding: EdgeInsets.zero,
    itemBuilder: (_) => [
      for (final tool in InputTool.values)
        if (allowDisabled || tool != InputTool.disabled)
          PopupMenuItem(value: tool, child: Text(toolLabels[tool]!)),
    ],
    onSelected: (selected) => setState(() => change(selected)),
  );

  @override
  Widget build(BuildContext context) => NoteDialog(
    title: '工具设置',
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        choice(
          'Pencil / 鼠标',
          pencil,
          (value) => pencil = value,
          allowDisabled: false,
        ),
        const SizedBox(height: 24),
        choice('单指工具', finger, (value) => finger = value),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: () =>
            Navigator.pop(context, ToolInputChoice(pencil, finger)),
        child: const Text('应用'),
      ),
    ],
  );
}
