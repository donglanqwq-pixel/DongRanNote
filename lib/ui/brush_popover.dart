import 'package:material_ui/material_ui.dart';

import 'menu_motion.dart';

import '../core/models.dart';
import 'editor_dialogs.dart' show brushNames;
import 'note_color_controls.dart';
import 'note_menu.dart' show NoteGlassSurface;

class BrushProperties extends StatefulWidget {
  const BrushProperties({
    super.key,
    required this.initial,
    required this.recentColors,
    required this.onChanged,
    this.onClose,
    this.current,
    this.inline = false,
    this.presetsMenu,
  });
  final VoidCallback? onClose;
  final bool inline;
  final Widget? presetsMenu;
  final BrushPreset initial;
  final BrushPreset? current;
  final List<int> recentColors;
  final ValueChanged<BrushPreset> onChanged;
  @override
  State<BrushProperties> createState() => _BrushPopoverState();
}

class _BrushPopoverState extends State<BrushProperties> {
  late BrushPreset brush = widget.initial;
  @override
  void didUpdateWidget(BrushProperties oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.current != null &&
        widget.current != oldWidget.current &&
        !identical(widget.current, brush)) {
      brush = widget.current!;
    }
  }

  void update(BrushPreset value) {
    setState(() => brush = value);
    widget.onChanged(value);
  }

  @override
  Widget build(BuildContext context) {
    final ink = Color(brush.color);
    final foreground = NoteGlassSurface.foregroundOf(context);
    final secondary = NoteGlassSurface.secondaryForegroundOf(context);
    final accent = NoteGlassSurface.accentOf(context);
    final useGridSelector = MediaQuery.textScalerOf(context).scale(12) > 16;
    Widget brushSelector() {
      Widget chipFor(BrushKind kind, {bool compactRow = false}) {
        final selected = kind == brush.kind;
        return ChoiceChip(
          label: Text(
            brushNames[kind]!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: compactRow
                ? TextStyle(
                    fontSize: 12,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  )
                : null,
          ),
          selected: selected,
          showCheckmark: false,
          visualDensity: compactRow ? VisualDensity.compact : null,
          materialTapTargetSize: compactRow
              ? MaterialTapTargetSize.shrinkWrap
              : null,
          padding: compactRow
              ? const EdgeInsets.symmetric(horizontal: 6, vertical: 2)
              : null,
          labelPadding: compactRow
              ? const EdgeInsets.symmetric(horizontal: 2)
              : null,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
          onSelected: (_) => update(brush.copyWith(kind: kind)),
        );
      }

      if (useGridSelector) {
        return Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [for (final kind in BrushKind.values) chipFor(kind)],
        );
      }
      return Row(
        children: [
          for (var i = 0; i < BrushKind.values.length; i++) ...[
            if (i > 0) const SizedBox(width: 4),
            Expanded(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: chipFor(BrushKind.values[i], compactRow: true),
              ),
            ),
          ],
        ],
      );
    }

    return SingleChildScrollView(
      key: const ValueKey('vertical-brush-properties'),
      padding: const EdgeInsets.fromLTRB(16, 15, 16, 17),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '调笔与配色',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: foreground,
                  ),
                ),
              ),
              ?widget.presetsMenu,
            ],
          ),
          const SizedBox(height: 10),
          brushSelector(),
          const SizedBox(height: 12),
          NoteColorControls(
            initialColor: widget.initial.color,
            color: brush.color,
            keyPrefix: 'brush',
            onChanged: (value) => update(brush.copyWith(color: value)),
          ),
          const SizedBox(height: 10),
          NoteColorSlider(
            label: '不透明度',
            value: brush.opacity,
            onChanged: (v) => update(brush.copyWith(opacity: v)),
            colors: [ink.withValues(alpha: 0), ink],
            sliderKey: const ValueKey('brush-opacity'),
            displayValue: '${(brush.opacity * 100).round()}%',
          ),
          const SizedBox(height: 10),
          NoteColorSlider(
            label: '粗细',
            value: brush.width,
            min: .5,
            max: 40,
            onChanged: (v) => update(brush.copyWith(width: v)),
            colors: NoteColorSlider.neutralTrack(context),
            sliderKey: const ValueKey('brush-width'),
            displayValue: brush.width.toStringAsFixed(1),
          ),
          NotePresence(
            visible: widget.recentColors.isNotEmpty,
            axis: Axis.vertical,
            alignment: Alignment.topLeft,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SizedBox(height: 10),
                Text(
                  '最近颜色',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: secondary,
                  ),
                ),
                const SizedBox(height: 6),
                NoteColorSwatches(
                  values: widget.recentColors.take(8).toList(),
                  color: brush.color,
                  onSelected: (value) => update(brush.copyWith(color: value)),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          NoteColorSlider(
            label: '平滑',
            value: brush.smoothing,
            onChanged: (v) => update(brush.copyWith(smoothing: v)),
            colors: [accent.withValues(alpha: .12), accent],
            displayValue: '${(brush.smoothing * 100).round()}%',
          ),
        ],
      ),
    );
  }
}
