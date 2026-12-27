import 'package:material_ui/material_ui.dart';

import 'menu_motion.dart';

import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../core/models.dart';
import 'setting_choice.dart';
import 'note_color_controls.dart';

/// Shared, retained paper editor for notebook pages and application defaults.
class PaperStyleControls extends StatefulWidget {
  const PaperStyleControls({
    super.key,
    required this.value,
    required this.onChanged,
    this.onResize,
    this.sourceKind,
    this.onAppearanceChanged,
  });
  final PaperStyle value;
  final BackgroundKind? sourceKind;
  final Future<bool> Function(PaperStyle)? onAppearanceChanged;
  final Future<bool> Function(PaperStyle) onChanged;
  final Future<bool> Function(PaperStyle)? onResize;

  @override
  State<PaperStyleControls> createState() => _PaperStyleControlsState();
}

class _PaperStyleControlsState extends State<PaperStyleControls> {
  static const _kinds = {
    BackgroundKind.blank: '空白',
    BackgroundKind.ruled: '横线',
    BackgroundKind.grid: '网格',
    BackgroundKind.dots: '点阵',
  };
  static const _sizes = [
    ('A4', 595.0, 842.0),
    ('A5', 420.0, 595.0),
    ('方形', 600.0, 600.0),
    ('横屏', 960.0, 540.0),
  ];
  // Each row reads from four light papers to four dark papers.
  static const _paperSwatches = [
    (0xfffffefa, '暖纸白'),
    (0xffffffff, '纯白'),
    (0xfffff3d6, '奶油白'),
    (0xfffff8ef, '暖象牙白'),
    (0xff101217, '墨黑'),
    (0xff1a1e28, '午夜蓝灰'),
    (0xff222b3b, '深海蓝灰'),
    (0xff262f35, '深蓝灰'),

    (0xfff0f0f2, '冷灰白'),
    (0xffe4e6eb, '银灰'),
    (0xfff3f6fc, '蓝白'),
    (0xffe8eff7, '淡蓝灰'),
    (0xff2a2a30, '石墨灰'),
    (0xff28252e, '暗紫灰'),
    (0xff3b3542, '烟紫灰'),
    (0xff353c4b, '岩蓝灰'),

    (0xfff5f0e8, '米白'),
    (0xffeadfd5, '柔砂纸'),
    (0xfff7f2fa, '紫白'),
    (0xffeee8f0, '淡紫灰'),
    (0xff312922, '暖棕灰'),
    (0xff433831, '可可棕灰'),
    (0xff30262e, '暗玫棕'),
    (0xff494450, '深雾紫灰'),
  ];
  static final _colors = [for (final (color, _) in _paperSwatches) color];
  static final _colorNames = [for (final (_, name) in _paperSwatches) name];
  static const _themes = {
    PaperTheme.original: '原样',
    PaperTheme.light: '亮色',
    PaperTheme.dark: '暗色',
  };
  late final _width = TextEditingController(text: _number(widget.value.width));
  late final _height = TextEditingController(
    text: _number(widget.value.height),
  );
  late final int _initialColor = widget.value.color;
  int? _draftColor;
  bool _draggingColor = false;
  bool _busy = false;
  String? _error;
  String _number(double v) => v == v.roundToDouble() ? '${v.toInt()}' : '$v';

  @override
  void didUpdateWidget(PaperStyleControls oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value.width != widget.value.width ||
        oldWidget.value.height != widget.value.height) {
      _width.text = _number(widget.value.width);
      _height.text = _number(widget.value.height);
      _error = null;
    }
  }

  Future<void> _change({
    double? width,
    double? height,
    BackgroundKind? kind,
    int? color,
    PaperTheme? theme,
  }) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final apply = width != null || height != null
          ? widget.onResize ?? widget.onChanged
          : theme != null || color != null
          ? widget.onAppearanceChanged ?? widget.onChanged
          : widget.onChanged;
      await apply(
        PaperStyle(
          width: width ?? widget.value.width,
          height: height ?? widget.value.height,
          kind: kind ?? widget.value.kind,
          color: color ?? widget.value.color,
          theme: theme ?? widget.value.theme,
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _chooseColor(int color) {
    if (_draggingColor) {
      setState(() => _draftColor = color);
    } else {
      _applyColor(color);
    }
  }

  Future<void> _applyColor(int color) async {
    try {
      await _change(
        color: color,
        theme: HSLColor.fromColor(Color(color)).lightness < .5
            ? PaperTheme.dark
            : PaperTheme.light,
      );
    } finally {
      if (mounted) setState(() => _draftColor = null);
    }
  }

  void _finishColor() {
    _draggingColor = false;
    final color = _draftColor;
    if (color != null) _applyColor(color);
  }

  void _resize({bool swap = false}) {
    final w = double.tryParse(_width.text), h = double.tryParse(_height.text);
    if (w == null ||
        h == null ||
        !w.isFinite ||
        !h.isFinite ||
        w < 30 ||
        h < 30 ||
        w > 20000 ||
        h > 20000) {
      setState(() => _error = '尺寸须为 30–20000 pt');
      return;
    }
    FocusScope.of(context).unfocus();
    _change(width: swap ? h : w, height: swap ? w : h);
  }

  @override
  Widget build(BuildContext context) => AbsorbPointer(
    absorbing: _busy,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingChoice<BackgroundKind>(
          label: '模板',
          currentValue: widget.sourceKind ?? widget.value.kind,
          valueLabel: switch (widget.sourceKind) {
            BackgroundKind.image => '图片',
            BackgroundKind.markdown || BackgroundKind.pdf => '原稿',
            _ => _kinds[widget.value.kind]!,
          },
          padding: EdgeInsets.zero,
          menuKey: const ValueKey('paper-kind-menu'),
          itemBuilder: (_) => [
            for (final entry in _kinds.entries)
              PopupMenuItem(value: entry.key, child: Text(entry.value)),
          ],
          onSelected: (kind) => _change(kind: kind),
        ),
        SettingChoice<PaperTheme>(
          label: '主题',
          currentValue: widget.value.theme,
          valueLabel: _themes[widget.value.theme]!,
          padding: EdgeInsets.zero,
          menuKey: const ValueKey('paper-theme-menu'),
          itemBuilder: (_) => [
            for (final entry in _themes.entries)
              PopupMenuItem(value: entry.key, child: Text(entry.value)),
          ],
          onSelected: (theme) => _change(theme: theme),
        ),
        SingleChildScrollView(
          key: const ValueKey('paper-size-presets-scroll'),
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (final size in _sizes) ...[
                if (size != _sizes.first) const SizedBox(width: 8),
                ChoiceChip(
                  key: ValueKey('paper-size-${size.$1}'),
                  label: Text(size.$1),
                  selected:
                      widget.value.width == size.$2 &&
                      widget.value.height == size.$3,
                  showCheckmark: false,
                  onSelected: (_) => _change(width: size.$2, height: size.$3),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: TextField(
                key: const ValueKey('paper-width'),
                controller: _width,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(
                  labelText: '宽 pt',
                  isDense: true,
                ),
                onSubmitted: (_) => _resize(),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: TextField(
                key: const ValueKey('paper-height'),
                controller: _height,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(
                  labelText: '高 pt',
                  isDense: true,
                ),
                onSubmitted: (_) => _resize(),
              ),
            ),
          ],
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            IconButton(
              tooltip: '交换纸张方向',
              icon: const Icon(LucideIcons.arrowLeftRight, size: 20),
              onPressed: () => _resize(swap: true),
            ),
            TextButton(onPressed: _resize, child: const Text('应用尺寸')),
          ],
        ),
        NotePresence(
          visible: _error != null,
          axis: Axis.vertical,
          alignment: Alignment.topLeft,
          child: Text(
            _error ?? '',
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        ),
        NoteColorControls(
          key: const ValueKey('paper-color-palette'),
          keyPrefix: 'paper',
          paletteValues: _colors,
          paletteNames: _colorNames,
          initialColor: _initialColor,
          color: _draftColor ?? widget.value.color,
          onChanged: _chooseColor,
          onChangeStart: () => _draggingColor = true,
          onChangeEnd: _finishColor,
        ),
      ],
    ),
  );

  @override
  void dispose() {
    _width.dispose();
    _height.dispose();
    super.dispose();
  }
}
