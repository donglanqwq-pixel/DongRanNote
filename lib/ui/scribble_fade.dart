import 'package:flutter/widgets.dart';

import 'dart:ui' as ui;

import '../core/geometry.dart';
import '../core/ink.dart';
import '../core/models.dart';
import 'note_painter.dart';

/// The previous composite in a small damaged region. Blending it back over
/// the committed paper keeps unaffected pixels, clipped stroke ends and the
/// original stacking order intact, even for translucent or overlapping ink.
class ScribbleFadePatch {
  ScribbleFadePatch._(this.before, this.after, this.gesture, this.bounds);

  static const duration = Duration(milliseconds: 220);
  final NotePage before, after;
  final List<NoteObject> gesture;
  final Rect bounds;

  static ScribbleFadePatch? fromEdit(
    NotePage before,
    NotePage after,
    List<List<InkPoint>> gesture,
    BrushPreset brush,
  ) {
    if (identical(before, after) && gesture.isEmpty) return null;
    final strokes = [
      for (final part in gesture)
        if (part.isNotEmpty)
          createInkStroke(part, brush, id: 'scribble-preview'),
    ];
    final old = before.objects, next = after.objects;
    var start = 0, oldEnd = old.length, newEnd = next.length;
    while (start < oldEnd &&
        start < newEnd &&
        identical(old[start], next[start])) {
      start++;
    }
    while (oldEnd > start &&
        newEnd > start &&
        identical(old[oldEnd - 1], next[newEnd - 1])) {
      oldEnd--;
      newEnd--;
    }
    final oldMiddle = old.getRange(start, oldEnd);
    final newMiddle = next.getRange(start, newEnd);
    final oldSet = Set<NoteObject>.identity()..addAll(oldMiddle);
    final newSet = Set<NoteObject>.identity()..addAll(newMiddle);
    Rect? damage;
    for (final object in [
      ...strokes,
      ...oldMiddle.where((object) => !newSet.contains(object)),
      ...newMiddle.where((object) => !oldSet.contains(object)),
    ]) {
      if (object.type != ObjectType.ink || object.points.isEmpty) continue;
      final bound = inkPaintBounds(object);
      damage = damage?.expandToInclude(bound) ?? bound;
    }
    if (damage == null) return null;
    final bounds = damage.inflate(1).intersect(Offset.zero & before.size);
    return bounds.isEmpty
        ? null
        : ScribbleFadePatch._(before, after, strokes, bounds);
  }
}

class ScribbleFadePaint extends CustomPainter {
  ScribbleFadePaint({
    required this.patch,
    required this.region,
    required this.paper,
    required this.canvasColor,
    required this.paperShadow,
    this.beforePicture,
  }) : super(repaint: paper.media);

  final ScribbleFadePatch patch;
  final Rect region;
  final NotePainter paper;
  final Color canvasColor;
  final BoxShadow paperShadow;
  final ui.Picture? beforePicture;

  @override
  void paint(Canvas canvas, Size size) {
    canvas
      ..save()
      ..clipRect(Offset.zero & size)
      ..translate(-region.left, -region.top);
    if (Color(paper.appearance.paperColor(patch.before.background)).a < 1) {
      // Flatten against the same paper underlay; otherwise a translucent paper
      // would receive its own tint twice inside the animated rectangle.
      canvas.drawRect(region, Paint()..color = canvasColor);
      canvas.drawRect(
        (Offset.zero & patch.before.size)
            .shift(paperShadow.offset)
            .inflate(paperShadow.spreadRadius),
        paperShadow.toPaint(),
      );
    }
    if (beforePicture case final picture?) {
      canvas.drawPicture(picture);
    } else {
      paper.paintBackground(canvas);
      for (final object in patch.before.objects) {
        final bounds = object.type == ObjectType.ink
            ? inkPaintBounds(object)
            : objectBounds(object);
        if (bounds.inflate(1).overlaps(region)) {
          paper.paintObject(canvas, object);
        }
      }
    }
    for (final stroke in patch.gesture) {
      paper.paintObject(canvas, stroke);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(ScribbleFadePaint oldDelegate) =>
      patch != oldDelegate.patch ||
      beforePicture != oldDelegate.beforePicture ||
      region != oldDelegate.region ||
      canvasColor != oldDelegate.canvasColor ||
      paperShadow != oldDelegate.paperShadow ||
      paper.media != oldDelegate.paper.media ||
      paper.pdfPixels != oldDelegate.paper.pdfPixels;
}
