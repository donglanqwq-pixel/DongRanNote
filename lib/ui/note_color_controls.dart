import 'dart:math' as math;

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import 'note_menu.dart' show NoteGlassSurface;
import 'note_square_palette.dart';

const _sliderEndInset = 12.0;

/// Row-major colors from the Pencil p03 color panel.
const noteColorPalette = <int>[
  0xfff7b4c6,
  0xfffbcfb4,
  0xfffae7b4,
  0xffd9efb4,
  0xffb6e8d6,
  0xffb6dcf6,
  0xffc6c9f6,
  0xffe3c6f6,
  0xfff0486e,
  0xfff5813c,
  0xffefc63c,
  0xff63be4a,
  0xff12b08c,
  0xff1e8fe0,
  0xff5b6ee0,
  0xffa94bd8,
  0xffc2274c,
  0xffc25618,
  0xffc29a18,
  0xff3d8a28,
  0xff0a7a5f,
  0xff1064a8,
  0xff3a4ca8,
  0xff7c2fa8,
];

/// Shared brush and object color editor. Keep HSL precision through feedback
/// from the 8-bit stored color, including an achromatic intermediate.
class NoteColorControls extends StatefulWidget {
  const NoteColorControls({
    super.key,
    required this.initialColor,
    required this.color,
    required this.onChanged,
    required this.keyPrefix,
    this.paletteValues = noteColorPalette,
    this.paletteNames,
    this.columns = 8,
    this.paletteCellKey,
    this.hueKey,
    this.saturationKey,
    this.lightnessKey,
    this.onChangeStart,
    this.onChangeEnd,
  });

  final int? initialColor, color;
  final ValueChanged<int> onChanged;
  final String keyPrefix;
  final List<int> paletteValues;
  final List<String>? paletteNames;
  final int columns;
  final Key Function(int index)? paletteCellKey;
  final Key? hueKey, saturationKey, lightnessKey;
  final VoidCallback? onChangeStart, onChangeEnd;

  @override
  State<NoteColorControls> createState() => _NoteColorControlsState();
}

class _NoteColorControlsState extends State<NoteColorControls> {
  late HSLColor hsl = HSLColor.fromColor(Color(widget.color ?? 0xff29282d));

  @override
  void didUpdateWidget(NoteColorControls oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.color != null &&
        widget.color != oldWidget.color &&
        hsl.toColor().toARGB32() != widget.color) {
      final next = HSLColor.fromColor(Color(widget.color!));
      hsl = next.saturation == 0 ? next.withHue(hsl.hue) : next;
    }
  }

  void choose(HSLColor value) {
    setState(() => hsl = value);
    widget.onChanged(value.toColor().toARGB32());
  }

  void chooseColor(int value) {
    final next = HSLColor.fromColor(Color(value));
    choose(next.saturation == 0 ? next.withHue(hsl.hue) : next);
  }

  @override
  Widget build(BuildContext context) {
    final foreground = NoteGlassSurface.foregroundOf(context);
    final hueColors = [
      for (var i = 0; i <= 6; i++)
        HSLColor.fromAHSL(1, i * 60.0, 1, .5).toColor(),
    ];
    Widget swatchTile(String label, int? argb) => Semantics(
      label: label,
      value: argb == null ? '混合颜色' : null,
      child: Container(
        width: 36,
        height: 28,
        decoration: BoxDecoration(
          color: argb == null ? foreground.withValues(alpha: .04) : Color(argb),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: foreground.withValues(alpha: .16)),
        ),
        alignment: Alignment.center,
        child: argb == null
            ? Icon(LucideIcons.minus, size: 18, color: foreground)
            : null,
      ),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        NoteColorSwatches(
          key: ValueKey('${widget.keyPrefix}-primary-palette'),
          values: widget.paletteValues,
          names: widget.paletteNames,
          columns: widget.columns,
          cellKey: widget.paletteCellKey,
          color: widget.color,
          cellKeyPrefix: '${widget.keyPrefix}-color',
          onSelected: chooseColor,
        ),
        const SizedBox(height: 10),
        Container(
          key: ValueKey('${widget.keyPrefix}-hsl-card'),
          constraints: const BoxConstraints(minHeight: 136),
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
          decoration: BoxDecoration(
            color: foreground.withValues(alpha: .04),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: foreground.withValues(alpha: .09)),
          ),
          child: Row(
            children: [
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  swatchTile('原颜色', widget.initialColor),
                  const SizedBox(height: 6),
                  swatchTile('新颜色', widget.color),
                ],
              ),
              const SizedBox(width: 14),
              // Slider keeps its value indicator portal mounted. Retain the
              // portals with the HSL panel so they cannot outlive its semantics
              // in the window overlay while the panel is offstage.
              Expanded(
                child: Overlay.wrap(
                  clipBehavior: Clip.none,
                  alwaysSizeToContent: true,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      NoteColorSlider(
                        label: 'H',
                        displayValue: '${hsl.hue.round()}°',
                        value: hsl.hue,
                        max: 360,
                        onChanged: (v) => choose(hsl.withHue(v)),
                        colors: hueColors,
                        sliderKey:
                            widget.hueKey ??
                            ValueKey('${widget.keyPrefix}-hue'),
                        onChangeStart: widget.onChangeStart,
                        onChangeEnd: widget.onChangeEnd,
                        reversed: false,
                      ),
                      const SizedBox(height: 1),
                      NoteColorSlider(
                        label: 'S',
                        displayValue: '${(hsl.saturation * 100).round()}%',
                        value: hsl.saturation,
                        max: 1,
                        onChanged: (v) => choose(hsl.withSaturation(v)),
                        colors: [
                          hsl.withSaturation(1).toColor(),
                          hsl.withSaturation(0).toColor(),
                        ],
                        sliderKey:
                            widget.saturationKey ??
                            ValueKey('${widget.keyPrefix}-saturation'),
                        onChangeStart: widget.onChangeStart,
                        onChangeEnd: widget.onChangeEnd,
                        reversed: true,
                      ),
                      const SizedBox(height: 1),
                      NoteColorSlider(
                        label: 'L',
                        displayValue: '${(hsl.lightness * 100).round()}%',
                        value: hsl.lightness,
                        max: 1,
                        onChanged: (v) => choose(hsl.withLightness(v)),
                        colors: const [Colors.white, Colors.black],
                        sliderKey:
                            widget.lightnessKey ??
                            ValueKey('${widget.keyPrefix}-lightness'),
                        onChangeStart: widget.onChangeStart,
                        onChangeEnd: widget.onChangeEnd,
                        reversed: true,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 4),
      ],
    );
  }
}

class NoteColorSwatches extends StatelessWidget {
  const NoteColorSwatches({
    super.key,
    required this.values,
    required this.color,
    required this.onSelected,
    this.cellKeyPrefix,
    this.names,
    this.columns = 8,
    this.cellKey,
  });
  final List<int> values;
  final int? color;
  final ValueChanged<int> onSelected;
  final String? cellKeyPrefix;
  final List<String>? names;
  final int columns;
  final Key Function(int index)? cellKey;

  @override
  Widget build(BuildContext context) => NoteSquarePalette(
    colors: values,
    names:
        names ??
        [
          for (final c in values)
            '#${c.toRadixString(16).padLeft(8, '0').substring(2)}',
        ],
    color: color,
    onSelected: onSelected,
    columns: columns,
    cellKey: cellKey,
    numberedLabels: false,
    labelPrefix: '颜色',
    cellKeyPrefix: cellKeyPrefix ?? 'color',
  );
}

class NoteColorSlider extends StatelessWidget {
  const NoteColorSlider({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
    required this.colors,
    this.min = 0,
    this.max = 1,
    this.sliderKey,
    this.displayValue,
    this.reversed = false,
    this.onChangeStart,
    this.onChangeEnd,
  });

  final String label;
  final double value, min, max;
  final ValueChanged<double> onChanged;
  final List<Color> colors;
  final Key? sliderKey;
  final String? displayValue;
  final bool reversed;
  final VoidCallback? onChangeStart, onChangeEnd;

  static List<Color> neutralTrack(BuildContext context) {
    final foreground = NoteGlassSurface.foregroundOf(context);
    final color = foreground.withValues(alpha: .16);
    return [color, color];
  }

  Widget _rail(
    BuildContext context,
    String name,
    double value,
    double min,
    double max,
    ValueChanged<double> onChanged,
    List<Color> colors, {
    Key? key,
    bool reversed = false,
  }) => SizedBox(
    height: 24,
    child: Stack(
      alignment: Alignment.center,
      children: [
        Positioned(
          left: _sliderEndInset,
          right: _sliderEndInset,
          child: Container(
            height: 7,
            decoration: BoxDecoration(
              gradient: LinearGradient(colors: colors),
              borderRadius: BorderRadius.circular(4),
              border: Border.all(
                color: NoteGlassSurface.foregroundOf(context)
                    .withValues(alpha: .12),
                width: 0.75,
              ),
            ),
          ),
        ),
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 7,
            trackShape: const _InsetSliderTrack(),
            activeTrackColor: Colors.transparent,
            inactiveTrackColor: Colors.transparent,
            thumbColor: Colors.white,
            overlayColor: NoteGlassSurface.accentOf(context)
                .withValues(alpha: .14),
            thumbShape: const _GlassSliderThumb(),
          ),
          child: Directionality(
            textDirection: reversed ? TextDirection.rtl : TextDirection.ltr,
            child: Slider(
              key: key,
              label: name,
              value: value.clamp(min, max),
              min: min,
              max: max,
              semanticFormatterCallback: (v) => '$name ${v.toStringAsFixed(2)}',
              onChanged: onChanged,
              onChangeStart: onChangeStart == null
                  ? null
                  : (_) => onChangeStart!(),
              onChangeEnd: onChangeEnd == null ? null : (_) => onChangeEnd!(),
            ),
          ),
        ),
      ],
    ),
  );
  @override
  Widget build(BuildContext context) {
    final foreground = NoteGlassSurface.foregroundOf(context);
    final secondary = NoteGlassSurface.secondaryForegroundOf(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: Theme.of(context).textTheme.labelSmall
                    ?.copyWith(color: foreground, fontWeight: FontWeight.w500),
              ),
            ),
            if (displayValue != null)
              Text(
                displayValue!,
                style: Theme.of(context).textTheme.labelSmall
                    ?.copyWith(color: secondary),
              ),
          ],
        ),
        _rail(
          context,
          label,
          value,
          min,
          max,
          onChanged,
          colors,
          key: sliderKey,
          reversed: reversed,
        ),
      ],
    );
  }
}

class _InsetSliderTrack extends RoundedRectSliderTrackShape {
  const _InsetSliderTrack();
  @override
  Rect getPreferredRect({
    required RenderBox parentBox,
    Offset offset = Offset.zero,
    required SliderThemeData sliderTheme,
    bool isEnabled = false,
    bool isDiscrete = false,
  }) => Rect.fromLTWH(
    offset.dx + _sliderEndInset,
    offset.dy + (parentBox.size.height - 6) / 2,
    math.max(0, parentBox.size.width - 2 * _sliderEndInset),
    6,
  );
}

class _GlassSliderThumb extends SliderComponentShape {
  const _GlassSliderThumb();
  @override
  Size getPreferredSize(bool isEnabled, bool isDiscrete) => const Size(16, 16);
  @override
  void paint(
    PaintingContext context,
    Offset center, {
    required Animation<double> activationAnimation,
    required Animation<double> enableAnimation,
    required bool isDiscrete,
    required TextPainter labelPainter,
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required TextDirection textDirection,
    required double value,
    required double textScaleFactor,
    required Size sizeWithOverflow,
  }) {
    context.canvas.drawCircle(center, 8, Paint()..color = Colors.white);
    context.canvas.drawCircle(
      center,
      8,
      Paint()
        ..color = const Color(0x22000000)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
  }
}
