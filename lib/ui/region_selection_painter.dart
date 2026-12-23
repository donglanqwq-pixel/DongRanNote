import 'package:material_ui/material_ui.dart';

/// Shared normalized crop outline for imported images and captured app frames.
class NoteRegionSelectionPainter extends CustomPainter {
  const NoteRegionSelectionPainter(this.crop);
  final Rect crop;
  @override
  void paint(Canvas canvas, Size size) {
    final region = Rect.fromLTWH(
      crop.left * size.width,
      crop.top * size.height,
      crop.width * size.width,
      crop.height * size.height,
    );
    final outside = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addRect(region);
    canvas.drawPath(
      outside,
      Paint()..color = Colors.black.withValues(alpha: .5),
    );
    canvas.drawRect(
      region,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
    for (final point in [
      region.topLeft,
      region.topRight,
      region.bottomLeft,
      region.bottomRight,
    ]) {
      canvas.drawCircle(point, 7, Paint()..color = Colors.white);
    }
  }

  @override
  bool shouldRepaint(NoteRegionSelectionPainter oldDelegate) =>
      oldDelegate.crop != crop;
}
