import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../core/models.dart';
import 'common.dart';
import 'note_dialog_route.dart';
import 'toolbar_popover.dart';
import 'note_dialog.dart';
import 'note_menu.dart' show noteDestructiveButtonStyleFor;

Future<Map<String, dynamic>?> showBrushPresetsDialog(
  BuildContext context,
  Map<String, dynamic> settings, {
  Rect? anchor,
  Rect? toolbar,
  Axis axis = Axis.horizontal,
}) => showNoteDialog<Map<String, dynamic>>(
  context: context,
  anchor: anchor,
  toolbar: toolbar,
  axis: axis,
  builder: (_) => _BrushPresetsDialog(settings),
);

class _BrushPresetsDialog extends StatefulWidget {
  const _BrushPresetsDialog(this.settings);
  final Map<String, dynamic> settings;
  @override
  State<_BrushPresetsDialog> createState() => _BrushPresetsDialogState();
}

class _BrushPresetsDialogState extends State<_BrushPresetsDialog> {
  late final presets = _maps('brushPresets');
  late final pinned = _maps('pinnedBrushes');
  List<Map<String, dynamic>> _maps(String key) => [
    for (final map in widget.settings[key] as List? ?? [])
      Map<String, dynamic>.from(map as Map),
  ];
  int _pinIndex(Map<String, dynamic> preset) =>
      pinned.indexWhere((p) => mapEquals(p, preset));

  @override
  Widget build(BuildContext context) => NoteDialog(
    title: '常用笔刷',
    content: presets.isEmpty
        ? const Text('在编辑器的“常用笔刷”菜单中保存当前笔刷，即可在这里固定、重命名或删除。')
        : ListView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            padding: EdgeInsets.zero,
            itemCount: presets.length,
            itemBuilder: (context, index) {
              final preset = presets[index];
              final brush = BrushPreset.fromJson(preset);
              final pin = _pinIndex(preset);
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: CircleAvatar(
                            radius: 10,
                            backgroundColor: Color(brush.color),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                preset['name'] as String? ?? '笔刷 ${index + 1}',
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                              Text(
                                '${brush.width.toStringAsFixed(1)} · ${(brush.opacity * 100).round()}%',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        IconButton(
                          tooltip: pin < 0 ? '固定到工具栏' : '取消固定',
                          icon: Icon(
                            pin < 0 ? LucideIcons.pin : LucideIcons.pinOff,
                          ),
                          onPressed: () => setState(() {
                            if (pin < 0) {
                              pinned.add(Map.of(preset));
                            } else {
                              pinned.removeAt(pin);
                            }
                          }),
                        ),
                        IconButton(
                          tooltip: '重命名预设',
                          icon: const Icon(LucideIcons.penLine),
                          onPressed: () async {
                            final name = await requestText(
                              context,
                              '重命名预设',
                              value: preset['name'] as String? ?? '笔刷',
                            );
                            if (name == null || !mounted) return;
                            setState(() {
                              final pin = _pinIndex(preset);
                              preset['name'] = name;
                              if (pin >= 0) pinned[pin] = Map.of(preset);
                            });
                          },
                        ),
                        IconButton(
                          tooltip: '删除预设',
                          style: noteDestructiveButtonStyleFor(context),
                          icon: const Icon(LucideIcons.trash2),
                          onPressed: () => setState(() {
                            if (pin >= 0) pinned.removeAt(pin);
                            presets.removeAt(index);
                          }),
                        ),
                      ],
                    ),
                  ],
                ),
              );
            },
          ),
    actions: [
      TextButton(
        onPressed: () => closeToolbarPopover(context),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: () => closeToolbarPopover(context, {
          'brushPresets': presets,
          'pinnedBrushes': pinned,
        }),
        child: const Text('保存'),
      ),
    ],
  );
}
