import 'package:flutter/widgets.dart';

class LivePaintLayer extends StatelessWidget {
  const LivePaintLayer({
    super.key,
    required this.painter,
    required this.hasContent,
    required this.canSeparate,
  });
  final CustomPainter painter;
  final bool Function() hasContent, canSeparate;
  @override
  Widget build(BuildContext context) => CustomPaint(painter: painter);
}
