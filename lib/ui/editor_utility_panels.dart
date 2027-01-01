import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'toolbar_geometry.dart';
import 'menu_motion.dart';

/// A single retained workspace, constrained to its parent safe area.
class EditorUtilityPanels extends StatefulWidget {
  const EditorUtilityPanels({
    super.key,
    required this.utilityVisible,
    this.prebuilt = false,
    required this.utilityBuilder,
    required this.toolbarGeometry,
    required this.toolbarBounds,
    required this.toolbarDock,
    required this.toolbarPosition,
  });
  final bool utilityVisible, prebuilt;
  final Widget Function(EdgeInsets contentInsets, double reveal) utilityBuilder;
  final FloatingToolbarGeometry toolbarGeometry;
  final Rect? Function() toolbarBounds;
  final String toolbarDock;
  final Offset? toolbarPosition;

  @override
  State<EditorUtilityPanels> createState() => _EditorUtilityPanelsState();
}

class _EditorUtilityPanelsState extends State<EditorUtilityPanels>
    with SingleTickerProviderStateMixin {
  static const _duration = Duration(milliseconds: 240);
  static const _margin = 12.0;
  late final _utility = AnimationController(
    animationBehavior: AnimationBehavior.preserve,
    vsync: this,
    duration: _duration,
    value: widget.utilityVisible ? 1 : 0,
  );
  (double, double)? _lastPlacement;
  EdgeInsets? _lastInsetTarget;
  bool _placementMoving = false, _insetMoving = false;

  @override
  void didUpdateWidget(EditorUtilityPanels oldWidget) {
    super.didUpdateWidget(oldWidget);
    void target(AnimationController controller, bool visible) {
      if (visible) {
        controller.forward();
      } else {
        controller.reverse();
      }
    }

    if (oldWidget.utilityVisible != widget.utilityVisible) {
      target(_utility, widget.utilityVisible);
    }
  }

  Widget _surface(Widget child, double opacity, bool interactive) =>
      NoteMotionInteraction(
        enabled: interactive,
        motion: _utility,
        child: Transform.scale(
          scale: .96 + .04 * opacity,
          alignment: Alignment.topLeft,
          child: child,
        ),
      );

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: Listenable.merge([
      _utility,
      widget.toolbarGeometry.widgetChanges,
    ]),
    builder: (context, _) => LayoutBuilder(
      builder: (context, constraints) {
        final safe = Rect.fromLTWH(
          _margin,
          _margin,
          math.max(0, constraints.maxWidth - 2 * _margin),
          math.max(0, constraints.maxHeight - 2 * _margin),
        );
        final compact = MediaQuery.sizeOf(context).shortestSide < 600;
        final targetWidth = compact ? 280.0 : 340.0;
        var width = math.min(targetWidth, safe.width);
        final leftEdgeToolbar =
            widget.toolbarDock == 'left' &&
            (widget.toolbarPosition == null ||
                widget.toolbarPosition!.dx <= .01);
        var left = leftEdgeToolbar ? safe.right - width : safe.left;
        final bar = widget.toolbarBounds();
        final rightEdgeToolbar =
            widget.toolbarDock == 'right' &&
            (widget.toolbarPosition == null ||
                widget.toolbarPosition!.dx >= .99);
        // The saved dock is stale while dragging. Only reserve a column
        // while the live surface is still against that edge.
        if (bar != null && bar.height > bar.width) {
          if (leftEdgeToolbar && bar.left <= safe.left) {
            width = math.min(width, safe.right - bar.right - 8);
            left = safe.right - width;
          } else if (rightEdgeToolbar && bar.right >= safe.right) {
            width = math.min(width, bar.left - safe.left - 8);
          }
        }
        final titleBounds = Rect.fromLTWH(left, safe.top, width, 44);
        final topInset =
            bar != null && bar.width >= bar.height && bar.overlaps(titleBounds)
            ? (bar.bottom + 8 - safe.top)
                  .clamp(0.0, math.max(0.0, safe.height - 44))
                  .toDouble()
            : 0.0;
        final bottomBounds = Rect.fromLTWH(left, safe.bottom - 44, width, 44);
        final bottomInset =
            bar != null && bar.width >= bar.height && bar.overlaps(bottomBounds)
            ? (safe.bottom - bar.top + 8)
                  .clamp(0.0, math.max(0.0, safe.height - 44 - topInset))
                  .toDouble()
            : 0.0;
        final contentInsets = EdgeInsets.only(
          top: topInset,
          bottom: bottomInset,
        );
        final hidden = _utility.isDismissed && !widget.utilityVisible;
        final duration = hidden
            ? Duration.zero
            : const Duration(milliseconds: 220);
        final opacity = Curves.easeOutCubic.transform(_utility.value);
        final keep = width > 0 && (widget.prebuilt || !hidden);
        final placement = (left, width);
        if (!keep || hidden || _lastPlacement == null) {
          _placementMoving = false;
          _insetMoving = false;
        } else {
          if (_lastPlacement != placement) _placementMoving = true;
          if (_lastInsetTarget != contentInsets) _insetMoving = true;
        }
        _lastPlacement = keep ? placement : null;
        _lastInsetTarget = keep ? contentInsets : null;

        return Stack(
          children: [
            if (keep)
              AnimatedPositioned(
                duration: duration,
                curve: Curves.easeInOutCubic,
                onEnd: () {
                  if (mounted && _placementMoving) {
                    setState(() => _placementMoving = false);
                  }
                },
                left: left,
                top: safe.top,
                bottom: _margin,
                width: width,
                child: Offstage(
                  offstage: hidden,
                  child: TickerMode(
                    enabled: !hidden,
                    child: TweenAnimationBuilder<EdgeInsets>(
                      tween: EdgeInsetsTween(
                        begin: contentInsets,
                        end: contentInsets,
                      ),
                      duration: duration,
                      curve: Curves.easeInOutCubic,
                      onEnd: () {
                        if (mounted && _insetMoving) {
                          setState(() => _insetMoving = false);
                        }
                      },
                      builder: (context, insets, _) => _surface(
                        widget.utilityBuilder(insets, opacity),
                        opacity,
                        widget.utilityVisible &&
                            !_utility.isAnimating &&
                            !_placementMoving &&
                            !_insetMoving,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    ),
  );

  @override
  void dispose() {
    _utility.dispose();
    super.dispose();
  }
}
