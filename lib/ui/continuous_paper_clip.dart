import 'package:flutter/widgets.dart';

/// Removes only the shadow overflow at a continuous paper join.
class ContinuousPaperClipper extends CustomClipper<Rect> {
  const ContinuousPaperClipper({
    required this.joinsBefore,
    required this.joinsAfter,
  });

  final bool joinsBefore, joinsAfter;

  @override
  Rect getClip(Size size) => Rect.fromLTRB(
    -64,
    joinsBefore ? 0 : -64,
    size.width + 64,
    joinsAfter ? size.height : size.height + 64,
  );

  @override
  bool shouldReclip(ContinuousPaperClipper oldClipper) =>
      joinsBefore != oldClipper.joinsBefore ||
      joinsAfter != oldClipper.joinsAfter;
}
