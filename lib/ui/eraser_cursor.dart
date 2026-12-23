import 'dart:math' as math;
import 'dart:ui';

/// The fill follows the effective document radius; edges stay thin on screen.
void paintEraserCursor(
  Canvas canvas, {
  required Offset center,
  required double radius,
  required double scale,
}) {
  canvas.drawCircle(
    center,
    radius,
    Paint()
      ..isAntiAlias = true
      ..color = const Color(0xffbdd9e8).withValues(alpha: .18),
  );
  final outerWidth = math.min(1.25 / scale, radius * .5);
  final innerWidth = math.min(.65 / scale, radius * .25);
  canvas.drawCircle(
    center,
    radius - outerWidth / 2,
    Paint()
      ..isAntiAlias = true
      ..style = PaintingStyle.stroke
      ..strokeWidth = outerWidth
      ..color = const Color(0xff253849).withValues(alpha: .6),
  );
  canvas.drawCircle(
    center,
    radius - outerWidth - innerWidth / 2,
    Paint()
      ..isAntiAlias = true
      ..style = PaintingStyle.stroke
      ..strokeWidth = innerWidth
      ..color = const Color(0xffffffff).withValues(alpha: .65),
  );
}
