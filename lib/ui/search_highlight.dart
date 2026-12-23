import 'package:material_ui/material_ui.dart';

import '../data/note_search.dart';

class SearchHighlightPainter extends CustomPainter {
  SearchHighlightPainter({required this.hit, required this.toScreen});
  final NoteSearchHit hit;
  final Offset Function(Offset point) toScreen;

  @override
  void paint(Canvas canvas, Size size) {
    final fill = Paint()..color = const Color(0x66ffcc40);
    final border = Paint()
      ..color = const Color(0xffa56800)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    // Union touching glyph boxes so overlapping glyphs do not darken the fill.
    final path = Path();
    for (final polygon in hit.polygons) {
      path.addPolygon(polygon.map(toScreen).toList(), true);
    }
    canvas.drawPath(path, fill);
    canvas.drawPath(path, border);
  }

  @override
  bool shouldRepaint(covariant SearchHighlightPainter oldDelegate) => true;
}
