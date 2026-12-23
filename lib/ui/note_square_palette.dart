import 'package:material_ui/material_ui.dart';

/// Contiguous square swatches with selection contained by the outer contour.
class NoteSquarePalette extends StatelessWidget {
  const NoteSquarePalette({
    super.key,
    required this.colors,
    required this.names,
    required this.color,
    required this.onSelected,
    required this.labelPrefix,
    required this.cellKeyPrefix,
    this.columns = 8,
    this.cellKey,
    this.numberedLabels = true,
  }) : assert(colors.length == names.length),
       assert(columns > 0);

  final List<int> colors;
  final List<String> names;
  final int? color;
  final ValueChanged<int> onSelected;
  final String labelPrefix;
  final String cellKeyPrefix;
  final int columns;
  final Key Function(int index)? cellKey;
  final bool numberedLabels;

  static const double _cornerRadius = 14;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final selected = color == null ? -1 : colors.indexOf(color!);
      final cell = constraints.maxWidth / columns;
      return ClipRRect(
        borderRadius: BorderRadius.circular(_cornerRadius),
        child: Stack(
          children: [
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var row = 0; row < (colors.length / columns).ceil(); row++)
                  Row(
                    children: [
                      for (var column = 0; column < columns; column++)
                        Expanded(
                          child: row * columns + column < colors.length
                              ? _swatch(row * columns + column)
                              : const SizedBox(),
                        ),
                    ],
                  ),
              ],
            ),
            if (selected >= 0)
              AnimatedPositioned(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeInOutCubic,
                left: selected % columns * cell,
                top: selected ~/ columns * cell,
                width: cell,
                height: cell,
                child: IgnorePointer(
                  child: AnimatedContainer(
                    key: ValueKey('$cellKeyPrefix-selection'),
                    duration: const Duration(milliseconds: 220),
                    curve: Curves.easeInOutCubic,
                    decoration: BoxDecoration(
                      borderRadius: _radius(selected),
                      border: Border.all(
                        color: Color(color!).computeLuminance() > .45
                            ? const Color(0xff253849)
                            : Colors.white,
                        width: 2,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      );
    },
  );

  BorderRadius _radius(int index) {
    final corner = Radius.circular(_cornerRadius);
    final lastRow = (colors.length - 1) ~/ columns;
    final row = index ~/ columns;
    final rowEnd = row == lastRow ? colors.length - 1 : columns - 1;
    return BorderRadius.only(
      topLeft: index == 0 ? corner : Radius.zero,
      topRight: row == 0 && index == rowEnd ? corner : Radius.zero,
      bottomLeft: row == lastRow && index % columns == 0 ? corner : Radius.zero,
      bottomRight: index == colors.length - 1 ? corner : Radius.zero,
    );
  }

  Widget _swatch(int index) {
    final radius = _radius(index);
    final selected = color == colors[index];
    return Semantics(
      label: numberedLabels
          ? '$labelPrefix ${index + 1} · ${names[index]}'
          : '$labelPrefix ${names[index]}',
      button: true,
      selected: selected,
      child: Tooltip(
        message: names[index],
        excludeFromSemantics: true,
        child: Material(
          color: Colors.transparent,
          borderRadius: radius,
          clipBehavior: Clip.antiAlias,
          child: Ink(
            decoration: BoxDecoration(
              color: Color(colors[index]),
              borderRadius: radius,
            ),
            child: InkWell(
              key: cellKey?.call(index) ?? ValueKey('$cellKeyPrefix-$index'),
              borderRadius: radius,
              onTap: () => onSelected(colors[index]),
              child: const AspectRatio(aspectRatio: 1),
            ),
          ),
        ),
      ),
    );
  }
}
