import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../core/models.dart';
import 'note_menu.dart';

/// Compact icon rows retain labels for touch hints and accessibility.
class SelectionArrangeMenu extends StatelessWidget {
  const SelectionArrangeMenu({
    super.key,
    required this.objects,
    required this.onSelected,
    this.toolbarBounds,
    this.controlKey,
  });
  final Rect? Function()? toolbarBounds;
  final GlobalKey? controlKey;
  final List<NoteObject> objects;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    final editable = objects.any((object) => !object.locked);
    final grouped =
        objects.isNotEmpty &&
        objects.first.groupId != null &&
        objects.every((object) => object.groupId == objects.first.groupId);
    return NoteContentMenuButton<String>(
      key: controlKey,
      toolbarBounds: toolbarBounds,
      tooltip: '排列与对齐',
      icon: const Icon(LucideIcons.alignStartVertical),
      onSelected: onSelected,
      contentBuilder: (menuContext, select) {
        Widget button(
          String value,
          String label,
          IconData icon, {
          bool enabled = true,
        }) => IconButton(
          tooltip: label,
          icon: Icon(icon, size: 20),
          onPressed: editable && enabled ? () => select(value) : null,
        );
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                button('front', '置于顶层', LucideIcons.bringToFront),
                button('back', '置于底层', LucideIcons.sendToBack),
                button(
                  grouped ? 'ungroup' : 'group',
                  grouped ? '取消分组' : '分组',
                  grouped ? LucideIcons.ungroup : LucideIcons.group,
                  enabled: grouped || objects.length > 1,
                ),
                button('cut', '剪切', LucideIcons.scissors),
              ],
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                button('left', '左对齐', LucideIcons.alignHorizontalJustifyStart),
                button(
                  'centerX',
                  '水平居中',
                  LucideIcons.alignHorizontalJustifyCenter,
                ),
                button('right', '右对齐', LucideIcons.alignHorizontalJustifyEnd),
                button(
                  'horizontal',
                  '水平等间距',
                  LucideIcons.alignHorizontalSpaceBetween,
                ),
              ],
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                button('top', '顶部对齐', LucideIcons.alignVerticalJustifyStart),
                button(
                  'centerY',
                  '垂直居中',
                  LucideIcons.alignVerticalJustifyCenter,
                ),
                button('bottom', '底部对齐', LucideIcons.alignVerticalJustifyEnd),
                button(
                  'vertical',
                  '垂直等间距',
                  LucideIcons.alignVerticalSpaceBetween,
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}
