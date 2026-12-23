import 'package:material_ui/material_ui.dart';

import 'note_menu.dart' show NoteGlassSurface;
import 'toolbar_popover.dart' show connectedToolbarPanelPath;
import 'toolbar_metrics.dart';

class ConnectedToolbarGeometry {
  const ConnectedToolbarGeometry(
    this.anchor,
    this.panel,
    this.toolbar,
    this.globalOrigin,
    this.devicePixelRatio, {
    this.hasPanel = true,
    this.highlightRadius = toolbarHighlightRadius,
    this.singleMenuItem = false,
  });
  final Offset anchor, globalOrigin;
  final Rect panel, toolbar;
  final double devicePixelRatio;
  final double highlightRadius;
  final bool hasPanel;
  final bool singleMenuItem;

  Path connectionPath(bool horizontal) => connectedToolbarPanelPath(
    anchor,
    panel,
    horizontal,
    highlightRadius: highlightRadius,
    matchPanelEdge: horizontal && singleMenuItem,
  );

  // Only the internal glass partition moves; layout and the toolbar's visible
  // outer contour retain their actual bounds. Both clips meet on one physical
  // pixel edge, so adjacent antialias coverage cannot expose the canvas.
  Rect glassPartition(bool horizontal) {
    double snap(double value, double origin) =>
        ((value + origin) * devicePixelRatio).round() / devicePixelRatio -
        origin;
    if (horizontal) {
      return panel.center.dx > anchor.dx
          ? Rect.fromLTRB(
              toolbar.left,
              toolbar.top,
              snap(toolbar.right, globalOrigin.dx),
              toolbar.bottom,
            )
          : Rect.fromLTRB(
              snap(toolbar.left, globalOrigin.dx),
              toolbar.top,
              toolbar.right,
              toolbar.bottom,
            );
    }
    return panel.center.dy > anchor.dy
        ? Rect.fromLTRB(
            toolbar.left,
            toolbar.top,
            toolbar.right,
            snap(toolbar.bottom, globalOrigin.dy),
          )
        : Rect.fromLTRB(
            toolbar.left,
            snap(toolbar.top, globalOrigin.dy),
            toolbar.right,
            toolbar.bottom,
          );
  }
}

class _ConnectedGlassClipper extends CustomClipper<Path> {
  const _ConnectedGlassClipper(
    this.geometry,
    this.toolbarPath,
    this.horizontal,
    this.opacity,
    Listenable changes,
  ) : super(reclip: changes);
  final ConnectedToolbarGeometry? Function() geometry;
  final Path Function(Rect) toolbarPath;
  final bool horizontal;
  final double Function() opacity;
  @override
  Path getClip(Size size) {
    final g = geometry();
    if (g == null || !g.hasPanel) return Path();
    if (opacity() == 0) return Path();
    return Path.combine(
      PathOperation.difference,
      g.connectionPath(horizontal),
      Path.combine(
        PathOperation.intersect,
        toolbarPath(g.glassPartition(horizontal)),
        Path()..addRect(g.glassPartition(horizontal)),
      ),
    );
  }

  @override
  bool shouldReclip(_ConnectedGlassClipper old) => true;
}

class _ToolbarGlassClipper extends CustomClipper<Path> {
  const _ToolbarGlassClipper(
    this.geometry,
    this.toolbarPath,
    this.horizontal,
    this.includePanel,
    this.opacity,
    Listenable changes,
  ) : super(reclip: changes);
  final ConnectedToolbarGeometry? Function() geometry;
  final Path Function(Rect) toolbarPath;
  final bool horizontal, includePanel;
  final double Function() opacity;
  @override
  Path getClip(Size size) {
    final g = geometry();
    if (g == null) return Path();
    final toolbar = toolbarPath(g.toolbar);
    if (!g.hasPanel || opacity() == 0) return toolbar;
    final connection = g.connectionPath(horizontal);
    if (includePanel) {
      // At rest the three pieces are one material. Even when two filters
      // share a BackdropKey, the narrower clip can change edge sampling.
      return Path.combine(PathOperation.union, toolbar, connection);
    }
    final partition = Path()..addRect(g.glassPartition(horizontal));
    // Extend only the toolbar's rounded shape to the snapped partition edge.
    // A rectangular extension also tints hidden neck pieces beyond end caps.
    return Path.combine(
      PathOperation.difference,
      Path.combine(
        PathOperation.union,
        toolbar,
        Path.combine(
          PathOperation.intersect,
          connection,
          toolbarPath(g.glassPartition(horizontal)),
        ),
      ),
      Path.combine(PathOperation.difference, connection, partition),
    );
  }

  @override
  bool shouldReclip(_ToolbarGlassClipper old) => true;
}

class _ConnectedGlassFill extends CustomPainter {
  const _ConnectedGlassFill(
    this.geometry,
    this.horizontal,
    this.color,
    this.opacity,
    Listenable changes,
  ) : super(repaint: changes);
  final ConnectedToolbarGeometry? Function() geometry;
  final bool horizontal;
  final Color color;
  final double Function() opacity;
  @override
  void paint(Canvas canvas, Size size) {
    final g = geometry();
    if (g == null) return;
    // The parent clip owns edge coverage. Painting the same path again would
    // multiply its fractional coverage and leave a light fringe at the join.
    canvas.drawColor(
      color.withValues(alpha: color.a * opacity()),
      BlendMode.srcOver,
    );
  }

  @override
  bool shouldRepaint(_ConnectedGlassFill old) => true;
}

class _ToolPropertyConnection extends CustomPainter {
  const _ToolPropertyConnection(
    this.geometry,
    this.opacity,
    this.horizontal,
    Listenable changes,
    this.toolbarBorder,
  ) : super(repaint: changes);
  final ConnectedToolbarGeometry? Function() geometry;
  final double Function() opacity;
  final bool horizontal;
  final Color? toolbarBorder;
  @override
  void paint(Canvas canvas, Size size) {
    final g = geometry();
    if (g == null) return;
    final connected = g.hasPanel && opacity() > 0;
    final path = connected ? g.connectionPath(horizontal) : Path();
    if (toolbarBorder case final border?) {
      final edge = RRect.fromRectAndRadius(
        g.toolbar,
        const Radius.circular(24),
      );
      final line = Paint()..style = PaintingStyle.stroke;
      canvas.save();
      canvas.clipPath(
        Path.combine(
          PathOperation.difference,
          Path()..addRect(Offset.zero & size),
          path,
        ),
      );
      canvas.drawRRect(edge.deflate(.5), line..color = border);
      canvas.restore();
      if (g.hasPanel && opacity() < 1) {
        canvas.save();
        canvas.clipPath(path);
        canvas.drawRRect(
          edge.deflate(.5),
          line..color = border.withValues(alpha: border.a * (1 - opacity())),
        );
        canvas.restore();
      }
    }
    if (!connected) return;
    canvas.drawPath(
      path,
      Paint()
        ..color = const Color(0xff3b82f6).withValues(alpha: opacity())
        ..strokeWidth = 2
        ..style = PaintingStyle.stroke,
    );
  }

  @override
  bool shouldRepaint(_ToolPropertyConnection old) => true;
}

/// Shared material for a toolbar and its physically connected panel.
class ConnectedToolbarGlass extends StatelessWidget {
  const ConnectedToolbarGlass({
    super.key,
    required this.geometry,
    required this.toolbarPath,
    required this.horizontal,
    required this.opacity,
    required this.changes,
    required this.color,
    this.backdropKey,
  });

  final ConnectedToolbarGeometry? Function() geometry;
  final Path Function(Rect) toolbarPath;
  final bool horizontal;
  final double Function() opacity;
  final Listenable changes;
  final Color color;
  final BackdropKey? backdropKey;

  @override
  Widget build(BuildContext context) {
    final unifiedGlass = opacity() == 1;
    final toolbarClip = _ToolbarGlassClipper(
      geometry,
      toolbarPath,
      horizontal,
      unifiedGlass,
      opacity,
      changes,
    );
    return IgnorePointer(
      child: Stack(
        fit: StackFit.expand,
        children: [
          ClipPath(
            clipper: toolbarClip,
            child: BackdropFilter(
              backdropGroupKey: backdropKey,
              // During reveal the panel must sample an untinted backdrop.
              // Applying the toolbar's tone here would feed that tone through
              // the panel's blur and brightness mapping a second time.
              filter: unifiedGlass
                  ? NoteGlassSurface.filterFor(
                      1,
                      brightness: Theme.of(context).brightness,
                    )
                  : NoteGlassSurface.blurFor(1),
              child: unifiedGlass
                  ? ColoredBox(color: color)
                  : const SizedBox.expand(),
            ),
          ),
          if (!unifiedGlass) ...[
            ClipPath(
              clipper: _ConnectedGlassClipper(
                geometry,
                toolbarPath,
                horizontal,
                opacity,
                changes,
              ),
              child: BackdropFilter(
                key: const ValueKey('toolbar-property-backdrop'),
                filter: NoteGlassSurface.filterFor(
                  opacity(),
                  brightness: Theme.of(context).brightness,
                ),
                child: CustomPaint(
                  painter: _ConnectedGlassFill(
                    geometry,
                    horizontal,
                    color,
                    opacity,
                    changes,
                  ),
                ),
              ),
            ),
            // Sample both surfaces before tinting the toolbar during fades.
            ClipPath(
              clipper: toolbarClip,
              child: BackdropFilter(
                filter: NoteGlassSurface.filterFor(
                  1,
                  sigma: 0,
                  brightness: Theme.of(context).brightness,
                ),
                child: ColoredBox(color: color),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class ConnectedToolbarOutline extends StatelessWidget {
  const ConnectedToolbarOutline({
    super.key,
    required this.geometry,
    required this.opacity,
    required this.horizontal,
    required this.changes,
    this.toolbarBorder,
  });
  final ConnectedToolbarGeometry? Function() geometry;
  final double Function() opacity;
  final bool horizontal;
  final Listenable changes;
  final Color? toolbarBorder;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: CustomPaint(
      painter: _ToolPropertyConnection(
        geometry,
        opacity,
        horizontal,
        changes,
        toolbarBorder,
      ),
    ),
  );
}
