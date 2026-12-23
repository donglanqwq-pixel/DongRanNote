import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// The library uses one line of sync status as its visual unit. Touch targets
/// extend outside the painted background, not into the next button.
abstract final class LibraryControls {
  static const iconSize = 18.0;
  static const radius = 14.0;
  static const statusPadding = EdgeInsets.symmetric(horizontal: 8, vertical: 6);
  static const target = 44.0;
  static const density = VisualDensity(horizontal: -1, vertical: -1);

  static bool phone(BuildContext context) =>
      MediaQuery.sizeOf(context).shortestSide < 600 &&
      switch (Theme.of(context).platform) {
        TargetPlatform.android || TargetPlatform.iOS => true,
        _ => false,
      };

  static double height(BuildContext context) {
    final style = Theme.of(context).textTheme.bodyMedium!;
    final size = MediaQuery.textScalerOf(context).scale(style.fontSize!);
    final line = (size * (style.height ?? 1)).roundToDouble();
    return math.max(iconSize, line) + statusPadding.vertical;
  }

  static double inset(BuildContext context) =>
      math.max(0.0, (target - height(context)) / 2);

  static final iconButton = IconButton.styleFrom(
    iconSize: iconSize,
    minimumSize: Size.zero,
    fixedSize: const Size.square(26),
    padding: EdgeInsets.zero,
    visualDensity: density,
    tapTargetSize: MaterialTapTargetSize.padded,
    shape: const CircleBorder(),
  );
}
