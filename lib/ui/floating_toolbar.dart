import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/gestures.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'input_tool_button.dart';
import 'common.dart' show ToolButton;
import 'note_menu.dart';
import 'toolbar_metrics.dart';
import 'toolbar_geometry.dart';
import 'toolbar_hold.dart';
import 'toolbar_connected_glass.dart';
import 'library_controls.dart';

const _propertyGap = 28.0;
const _axisCellFadeMargin = 6.0;

/// Save the position and edge together so restoring a palette keeps both its
/// location and the orientation selected during the same drag.
@immutable
class ToolbarPlacement {
  const ToolbarPlacement({required this.position, required this.dock});

  final Offset position;
  final String dock;
}

/// Settle each independently scrollable row on the shared integer grid.
class _ToolbarGridPhysics extends ScrollPhysics {
  const _ToolbarGridPhysics(this.extent, {super.parent});
  final double extent;

  @override
  _ToolbarGridPhysics applyTo(ScrollPhysics? ancestor) =>
      _ToolbarGridPhysics(extent, parent: buildParent(ancestor));

  @override
  Simulation? createBallisticSimulation(
    ScrollMetrics position,
    double velocity,
  ) {
    if ((velocity < 0 && position.pixels <= position.minScrollExtent) ||
        (velocity > 0 && position.pixels >= position.maxScrollExtent)) {
      return super.createBallisticSimulation(position, velocity);
    }
    final tolerance = toleranceFor(position);
    final projected = position.pixels + velocity * .12;
    final target = (projected / extent).round() * extent;
    final bounded = target.clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if ((bounded - position.pixels).abs() < tolerance.distance) return null;
    return ScrollSpringSimulation(
      spring,
      position.pixels,
      bounded,
      velocity,
      tolerance: tolerance,
    );
  }
}

class _ToolbarPressFeedback extends StatefulWidget {
  const _ToolbarPressFeedback({required this.child});
  final Widget child;
  @override
  State<_ToolbarPressFeedback> createState() => _ToolbarPressFeedbackState();
}

class _ToolbarPressFeedbackState extends State<_ToolbarPressFeedback> {
  bool pressed = false;

  void _release() {
    if (mounted && pressed) setState(() => pressed = false);
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (_) => setState(() => pressed = true),
    onPointerUp: (_) => _release(),
    onPointerCancel: (_) => _release(),
    child: AnimatedScale(
      scale: pressed ? .88 : 1,
      duration: const Duration(milliseconds: 100),
      child: widget.child,
    ),
  );
}

/// Resolve visibility only after the scrolling viewport has laid out. A cell
/// fades as a whole before its highlight or glyph can reach a clipping edge.
class _ToolbarAxisCell extends SingleChildRenderObjectWidget {
  const _ToolbarAxisCell({
    super.key,
    this.resolveOpacity,
    required super.child,
  });
  final double Function(RenderBox)? resolveOpacity;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _ToolbarAxisCellBox(resolveOpacity);

  @override
  void updateRenderObject(
    BuildContext context,
    _ToolbarAxisCellBox renderObject,
  ) {
    renderObject.resolveOpacity = resolveOpacity;
    renderObject.markNeedsPaint();
  }
}

class _ToolbarAxisCellBox extends RenderProxyBox {
  _ToolbarAxisCellBox(this.resolveOpacity);
  double Function(RenderBox)? resolveOpacity;
  double get paintOpacity => resolveOpacity?.call(this) ?? 1;

  @override
  void paint(PaintingContext context, Offset offset) {
    final alpha = (paintOpacity * 255).round();
    if (alpha == 0) return;
    if (alpha == 255) {
      super.paint(context, offset);
    } else {
      context.pushOpacity(offset, alpha, super.paint);
    }
  }
}

/// Paint only the live row during an axis morph, not its rectangular envelope.
/// Its complete rounded ends stay inside the laid-out surface bounds.
class _ToolbarSurfaceClipper extends CustomClipper<Path> {
  const _ToolbarSurfaceClipper({required this.radius, this.axisPath});
  final double radius;
  final Path Function(Size)? axisPath;
  bool get diagonal => axisPath != null;

  @override
  Path getClip(Size size) =>
      axisPath?.call(size) ??
      (Path()..addRRect(
        RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(radius)),
      ));

  @override
  bool shouldReclip(_ToolbarSurfaceClipper old) =>
      radius != old.radius || diagonal || old.diagonal;
}

Path _roundChannel(Offset start, Offset end, double radius) {
  final delta = end - start;
  if (delta.distance < .001) {
    return Path()..addOval(Rect.fromCircle(center: start, radius: radius));
  }
  final normal = Offset(-delta.dy, delta.dx) * (radius / delta.distance);
  final a = start + normal, b = end + normal;
  final c = end - normal, d = start - normal;
  final ends = Path()
    ..addOval(Rect.fromCircle(center: start, radius: radius))
    ..addOval(Rect.fromCircle(center: end, radius: radius));
  final middle = Path()..addPolygon([a, b, c, d], true);
  return Path.combine(PathOperation.union, ends, middle);
}

class _ToolbarOutline extends CustomPainter {
  const _ToolbarOutline({
    required this.color,
    required this.radius,
    this.highlightRadius = toolbarHighlightRadius,
    this.axisClipper,
    this.gapX,
    this.gapAtBottom = true,
    this.gapY,
    this.gapAtRight = true,
    this.propertyCenter = Offset.zero,
    this.connectionOpacity,
    this.singleMenuConnection,
  });
  final Color color;
  final double radius;
  final double highlightRadius;
  final _ToolbarSurfaceClipper? axisClipper;
  final double? gapX;
  final bool gapAtBottom;
  final double? gapY;
  final bool gapAtRight;
  final Offset propertyCenter;
  final double Function()? connectionOpacity;
  final Path? Function()? singleMenuConnection;
  @override
  void paint(Canvas canvas, Size size) {
    if (axisClipper != null) {
      // The outside half of this shared-path stroke is clipped, leaving the
      // same 1px inner border as the settled rounded rectangle.
      canvas.drawPath(
        axisClipper!.getClip(size),
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
      return;
    }
    canvas.save();
    final connected = (connectionOpacity?.call() ?? 1) > 0;
    final singleConnection = connected ? singleMenuConnection?.call() : null;
    if (singleConnection != null) {
      canvas.clipPath(
        Path.combine(
          PathOperation.difference,
          Path()..addRect(Offset.zero & size),
          singleConnection,
        ),
      );
    }
    if (gapX != null && connected) {
      final gap = Rect.fromLTWH(
        gapX! - highlightRadius,
        gapAtBottom ? size.height - 2 : 0,
        highlightRadius * 2,
        2,
      );
      canvas.clipPath(
        Path.combine(
          PathOperation.difference,
          Path()..addRect(Offset.zero & size),
          Path()..addRect(gap),
        ),
      );
    }
    if (gapY != null && connected) {
      final gap = Rect.fromLTWH(
        gapAtRight ? size.width - 2 : 0,
        gapY! - highlightRadius,
        2,
        highlightRadius * 2,
      );
      canvas.clipPath(
        Path.combine(
          PathOperation.difference,
          Path()..addRect(Offset.zero & size),
          Path()..addRect(gap),
        ),
      );
    }
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        (Offset.zero & size).deflate(.5),
        Radius.circular(radius),
      ),
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_ToolbarOutline oldDelegate) =>
      color != oldDelegate.color ||
      radius != oldDelegate.radius ||
      highlightRadius != oldDelegate.highlightRadius ||
      axisClipper?.diagonal == true ||
      axisClipper?.diagonal != oldDelegate.axisClipper?.diagonal ||
      gapX != oldDelegate.gapX ||
      gapAtBottom != oldDelegate.gapAtBottom ||
      gapY != oldDelegate.gapY ||
      gapAtRight != oldDelegate.gapAtRight ||
      propertyCenter != oldDelegate.propertyCenter ||
      singleMenuConnection != oldDelegate.singleMenuConnection ||
      connectionOpacity != oldDelegate.connectionOpacity;
}

class _PropertyResize extends StatelessWidget {
  const _PropertyResize({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedSize(
    duration: const Duration(milliseconds: 220),
    curve: Curves.easeInOutCubic,
    alignment: Alignment.topLeft,
    child: child,
  );
}

/// Measure actual content before anchoring; short panels keep no empty tail.
class _ToolbarPanelLayout extends SingleChildLayoutDelegate {
  const _ToolbarPanelLayout({
    required this.toolbar,
    required this.anchor,
    required this.margin,
    required this.maxPanelWidth,
    required this.maxPanelHeight,
    required this.side,
    required this.below,
    required this.right,
    this.resolvePosition,
    super.relayout,
  });
  final Rect toolbar;
  final Offset anchor;
  final EdgeInsets margin;
  final double maxPanelWidth, maxPanelHeight;
  final bool side, below, right;
  final Offset Function(Offset target, Size size, Size childSize)?
  resolvePosition;
  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints(maxWidth: maxPanelWidth, maxHeight: maxPanelHeight);
  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final x = side
        ? (right
              ? toolbar.left - _propertyGap - childSize.width
              : toolbar.right + _propertyGap)
        : anchor.dx - childSize.width / 2;
    final y = side
        ? anchor.dy - childSize.height / 2
        : (below
              ? toolbar.bottom + _propertyGap
              : toolbar.top - _propertyGap - childSize.height);
    final target = Offset(
      x.clamp(
        margin.left,
        math.max(margin.left, size.width - margin.right - childSize.width),
      ),
      y.clamp(
        margin.top,
        math.max(margin.top, size.height - margin.bottom - childSize.height),
      ),
    );
    return resolvePosition?.call(target, size, childSize) ?? target;
  }

  @override
  bool shouldRelayout(_ToolbarPanelLayout old) =>
      toolbar != old.toolbar ||
      anchor != old.anchor ||
      margin != old.margin ||
      maxPanelWidth != old.maxPanelWidth ||
      maxPanelHeight != old.maxPanelHeight ||
      side != old.side ||
      below != old.below ||
      right != old.right ||
      resolvePosition != old.resolvePosition;
}

// Placement can detect an occluded old position during layout. Read that same
// value when painting contents, just as the connected glass/outline painters do.
class _LayoutOpacity extends SingleChildRenderObjectWidget {
  const _LayoutOpacity({required this.readOpacity, super.key, super.child});
  final double Function() readOpacity;

  @override
  _RenderLayoutOpacity createRenderObject(BuildContext context) =>
      _RenderLayoutOpacity(readOpacity);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderLayoutOpacity renderObject,
  ) {
    renderObject.readOpacity = readOpacity;
  }
}

class _RenderLayoutOpacity extends RenderProxyBox {
  _RenderLayoutOpacity(this._readOpacity);
  double Function() _readOpacity;
  final _layer = LayerHandle<OpacityLayer>();
  double get opacity => _readOpacity().clamp(0, 1);
  set readOpacity(double Function() value) {
    _readOpacity = value;
    markNeedsPaint();
    markNeedsSemanticsUpdate();
  }

  @override
  bool get alwaysNeedsCompositing => child != null;

  @override
  void paint(PaintingContext context, Offset offset) {
    final alpha = (opacity * 255).round();
    if (child == null || alpha == 0) {
      _layer.layer = null;
    } else if (alpha == 255) {
      _layer.layer = null;
      super.paint(context, offset);
    } else {
      _layer.layer = context.pushOpacity(
        offset,
        alpha,
        super.paint,
        oldLayer: _layer.layer,
      );
    }
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) =>
      opacity > 0 && super.hitTest(result, position: position);

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    if (opacity > 0) super.visitChildrenForSemantics(visitor);
  }

  @override
  void dispose() {
    _layer.layer = null;
    super.dispose();
  }
}

/// Keep one live panel while its measured content moves to a new attachment
/// side. Ordinary dragging follows the grip immediately; only side changes
/// interpolate from the last actually laid-out position.
class _MovingToolbarPanel extends StatefulWidget {
  const _MovingToolbarPanel({
    required this.layout,
    required this.motion,
    required this.hidden,
    super.key,
    required this.child,
  });
  final _ToolbarPanelLayout layout;
  final AnimationController motion;
  final bool hidden;
  final Widget child;
  @override
  State<_MovingToolbarPanel> createState() => _MovingToolbarPanelState();
}

class _MovingToolbarPanelState extends State<_MovingToolbarPanel> {
  AnimationController get motion => widget.motion;
  Offset? current, start;
  int generation = 0;
  bool pending = false, startOccluded = false;
  double get progress => pending ? 0 : motion.value;
  double get visualOpacity => start == null
      ? 1
      : progress < .5 && startOccluded
      ? 0
      : (2 * progress - 1).abs();

  String side(_ToolbarPanelLayout l) =>
      l.side ? (l.right ? 'left' : 'right') : (l.below ? 'below' : 'above');

  @override
  void didUpdateWidget(_MovingToolbarPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Carry the old attachment with the live pen before changing sides. A
    // pointer jump must not leave the panel behind with a screen-long neck.
    final delta = widget.layout.anchor - oldWidget.layout.anchor;
    if (current != null) current = current! + delta;
    if (start != null) start = start! + delta;
    if (widget.hidden) {
      start = null;
      pending = false;
      generation++;
    } else if (side(oldWidget.layout) != side(widget.layout)) {
      start = current;
      pending = true;
      final token = ++generation;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || token != generation) return;
        pending = false;
        motion.forward(from: 0);
      });
    }
  }

  Offset position(Offset target, Size size, Size childSize) {
    final margin = widget.layout.margin;
    Offset clamp(Offset value) => Offset(
      value.dx.clamp(
        margin.left,
        math.max(margin.left, size.width - margin.right - childSize.width),
      ),
      value.dy.clamp(
        margin.top,
        math.max(margin.top, size.height - margin.bottom - childSize.height),
      ),
    );
    if (start != null) start = clamp(start!);
    startOccluded =
        start != null && (start! & childSize).overlaps(widget.layout.toolbar);
    // Fade through the side change instead of flying the panel through the
    // primary controls. A short inward slide accompanies its arrival.
    final l = widget.layout;
    final normal = l.side
        ? Offset(l.right ? -1 : 1, 0)
        : Offset(0, l.below ? 1 : -1);
    final value = start == null
        ? target
        : progress < .5
        ? start!
        : target +
              normal *
                  (12 *
                      (1 - Curves.easeOutCubic.transform((progress - .5) * 2)));
    return current = clamp(value);
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: motion,
    builder: (context, child) {
      final l = widget.layout;
      return CustomSingleChildLayout(
        delegate: _ToolbarPanelLayout(
          toolbar: l.toolbar,
          anchor: l.anchor,
          margin: l.margin,
          maxPanelWidth: l.maxPanelWidth,
          maxPanelHeight: l.maxPanelHeight,
          side: l.side,
          below: l.below,
          right: l.right,
          resolvePosition: position,
          relayout: motion,
        ),
        child: _LayoutOpacity(
          key: const ValueKey('property-placement-opacity'),
          readOpacity: () => visualOpacity,
          child: IgnorePointer(
            ignoring: pending || motion.isAnimating,
            child: ExcludeFocus(
              excluding: pending || motion.isAnimating,
              child: ExcludeSemantics(
                excluding: pending || motion.isAnimating,
                child: child,
              ),
            ),
          ),
        ),
      );
    },
    child: widget.child,
  );
}

/// A palette over the canvas. Its saved position is relative to the available
/// editor bounds, so rotating a tablet never leaves the controls off screen.
class FloatingToolbar extends StatefulWidget {
  const FloatingToolbar({
    super.key,
    required this.children,
    required this.onPlacementChanged,
    this.secondaryChildren = const [],
    this.header,
    this.properties,
    this.propertyAnchorKey,
    this.propertiesMaxWidth = 340,
    this.editingText = false,
    this.propertiesMaxHeight = 520,
    this.onDismissProperties,
    this.onPropertiesDismissed,
    this.collapsed = false,
    this.onExpand,
    this.position,
    this.dock = 'top',
    this.compact = true,
    this.scale = 1,
    this.reversed = false,
    this.geometry,
  });

  final List<Widget> children;
  final List<Widget> secondaryChildren;
  final Widget? header;
  final Widget? properties;
  final double propertiesMaxWidth, propertiesMaxHeight;
  final bool editingText;
  final GlobalKey? propertyAnchorKey;
  final VoidCallback? onDismissProperties;
  final VoidCallback? onPropertiesDismissed;
  final bool collapsed;
  final VoidCallback? onExpand;
  final ValueChanged<ToolbarPlacement> onPlacementChanged;
  final Offset? position;
  final String dock;
  final bool compact, reversed;
  final double scale;
  double get cellExtent => (compact ? 44 : 48) * scale;
  final FloatingToolbarGeometry? geometry;

  @override
  State<FloatingToolbar> createState() => _FloatingToolbarState();
}

class _FloatingToolbarState extends State<FloatingToolbar>
    with TickerProviderStateMixin {
  final _fallbackSurfaceKey = GlobalKey();
  GlobalKey get _surfaceKey =>
      widget.geometry?.surfaceKey ?? _fallbackSurfaceKey;
  late final AnimationController _geometryPulse;
  final _propertyLayoutKey = GlobalKey();
  final _propertyGeometryChanges = ValueNotifier<int>(0);
  final _propertyFocusScope = FocusScopeNode(debugLabel: 'Toolbar properties');
  final _glassBackdropKey = BackdropKey();
  final _movingPanelKey = GlobalKey<_MovingToolbarPanelState>();
  final _primaryScroll = ScrollController();
  final _primaryViewportKey = GlobalKey();
  final _secondaryScroll = ScrollController();
  final _secondaryViewportKey = GlobalKey();
  final _primaryGridKey = GlobalKey();
  Object? _phoneSelectionPosition;
  final _gripGeometryKey = GlobalKey();
  late final AnimationController _orientation;
  late final AnimationController _dockTravel;
  Offset? _dockTravelFrom, _dockTravelTarget;
  bool _dockTravelQueued = false;
  late final AnimationController _collapseAnimation;
  late final AnimationController _primaryLayoutAnimation;
  late double _primaryCountFrom, _primaryCountTo;
  late double _axisCountFrom, _axisCountTo;
  late double _buttonExtentFrom, _buttonExtentTo;
  late double _scaleFrom, _scaleTo;
  Map<Object, double> _primaryFrom = {}, _secondaryFrom = {};
  late double _secondaryCountFrom, _secondaryCountTo;
  Size? _lastGridLimits, _lastGridLengths;
  Size? _gridFromLimits, _gridFromLengths;
  late final AnimationController _propertiesAnimation;
  late final AnimationController _secondaryAnimation;
  late final AnimationController _propertyPlacementAnimation;
  late final AnimationController _propertySwitchAnimation;
  List<Widget> _retainedSecondary = [];
  Widget? _retainedProperties;
  late double _retainedPropertiesMaxWidth, _retainedPropertiesMaxHeight;
  Offset? _lastDragPoint;
  Offset? _anchorFrom, _anchorTarget;
  Offset? get _anchorOffset => _anchorTarget == null
      ? null
      : Offset.lerp(
          _anchorFrom ?? _anchorTarget,
          _anchorTarget,
          Curves.easeInOutCubic.transform(_propertySwitchAnimation.value),
        );
  Offset? _position, _dragStartPosition;
  double _defaultTopFraction = 0;
  late String _dock;
  late bool _horizontalBefore, _verticalBefore;
  bool? _pendingRowBefore;
  bool _rowRelocating = false;
  double? _pendingOrientation;
  String? _pendingDock;
  String? _dragStartDock;
  Offset _gripFraction = const Offset(.5, .5);
  Offset? _surfaceGrab;
  int? _dragPointer;
  late ValueChanged<Offset> _updateDrag;
  bool get _dragging => _dragPointer != null;
  Offset _bubblePosition = const Offset(1, 1);
  Offset? _bubbleDragStart;
  double get _headerHeight => widget.header == null ? 0 : 40;

  static String _validDock(String value) =>
      const {'top', 'bottom', 'left', 'right'}.contains(value) ? value : 'top';

  static Offset? _validPosition(Offset? value) =>
      value == null || !value.dx.isFinite || !value.dy.isFinite
      ? null
      : Offset(value.dx.clamp(0.0, 1.0), value.dy.clamp(0.0, 1.0));

  @override
  void initState() {
    super.initState();
    _propertySwitchAnimation =
        AnimationController(
          animationBehavior: AnimationBehavior.preserve,
          vsync: this,
          duration: const Duration(milliseconds: 220),
          value: 1,
        )..addListener(() {
          if (mounted) setState(() {});
          _trackGeometry();
        });
    _primaryCountFrom = _primaryCountTo = widget.children.length.toDouble();
    _secondaryCountFrom = _secondaryCountTo = widget.secondaryChildren.length
        .toDouble();
    _axisCountFrom = _axisCountTo = math
        .min(
          11,
          math.max(widget.children.length, widget.secondaryChildren.length - 1),
        )
        .toDouble();
    _buttonExtentFrom = _buttonExtentTo = widget.cellExtent;
    _scaleFrom = _scaleTo = widget.scale;
    _primaryLayoutAnimation =
        AnimationController(
            animationBehavior: AnimationBehavior.preserve,
            vsync: this,
            duration: const Duration(milliseconds: 220),
            value: 1,
          )
          ..addListener(() {
            if (mounted) setState(() {});
            _trackGeometry();
          })
          ..addStatusListener((status) {
            if (status == AnimationStatus.completed) _syncCollapse();
          });
    _geometryPulse = AnimationController(
      animationBehavior: AnimationBehavior.preserve,
      vsync: this,
      duration: const Duration(milliseconds: 220),
    )..addListener(_invalidateGeometry);
    _collapseAnimation =
        AnimationController(
            animationBehavior: AnimationBehavior.preserve,
            vsync: this,
            duration: const Duration(milliseconds: 280),
            value: widget.collapsed ? 1 : 0,
          )
          ..addListener(() {
            if (mounted) setState(() {});
            _trackGeometry();
          })
          ..addStatusListener((status) {
            if (status == AnimationStatus.completed ||
                status == AnimationStatus.dismissed) {
              _syncSecondary();
              _syncProperties();
            }
          });
    _primaryScroll.addListener(() {
      if (mounted && widget.properties != null) setState(() {});
    });
    _retainedProperties = widget.properties;
    _retainedPropertiesMaxWidth = widget.propertiesMaxWidth;
    _retainedPropertiesMaxHeight = widget.propertiesMaxHeight;
    _retainedSecondary = widget.secondaryChildren;
    _secondaryAnimation =
        AnimationController(
            animationBehavior: AnimationBehavior.preserve,
            vsync: this,
            duration: const Duration(milliseconds: 220),
            reverseDuration: const Duration(milliseconds: 160),
            value: widget.secondaryChildren.isEmpty || widget.collapsed ? 0 : 1,
          )
          ..addListener(() {
            if (mounted) {
              setState(() {});
            }
          })
          ..addStatusListener(_secondaryStatus);
    _propertiesAnimation =
        AnimationController(
            animationBehavior: AnimationBehavior.preserve,
            vsync: this,
            duration: const Duration(milliseconds: 160),
            reverseDuration: const Duration(milliseconds: 240),
            value: widget.properties == null || widget.collapsed ? 0 : 1,
          )
          ..addListener(() {
            if (mounted) setState(() {});
          })
          ..addStatusListener((status) {
            if (status == AnimationStatus.dismissed) {
              _syncSecondary();
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted &&
                    widget.properties == null &&
                    _propertiesAnimation.isDismissed) {
                  widget.onPropertiesDismissed?.call();
                }
              });
            }
            _syncCollapse();
          });
    _secondaryAnimation.addListener(_trackGeometry);
    _propertiesAnimation.addListener(_trackGeometry);
    _position = _validPosition(widget.position);
    _dock = _validDock(widget.dock);
    _horizontalBefore = _dock == 'bottom';
    _verticalBefore = _dock == 'right';
    _propertyPlacementAnimation =
        AnimationController(
          animationBehavior: AnimationBehavior.preserve,
          vsync: this,
          duration: const Duration(milliseconds: 360),
          value: 1,
        )..addListener(() {
          if (mounted) setState(() {});
        });
    _orientation =
        AnimationController(
          animationBehavior: AnimationBehavior.preserve,
          vsync: this,
          duration: const Duration(milliseconds: 220),
          value: _vertical ? 1 : 0,
        )..addListener(() {
          if (mounted) setState(() {});
        });
    _dockTravel =
        AnimationController(
            animationBehavior: AnimationBehavior.preserve,
            vsync: this,
            duration: _orientation.duration,
            value: 1,
          )
          ..addListener(() {
            if (mounted) setState(() {});
            _trackGeometry();
          })
          ..addStatusListener((status) {
            if (status == AnimationStatus.completed) {
              _dockTravelFrom = _dockTravelTarget = null;
              _syncSecondary();
            }
          });
    _orientation.addListener(_trackGeometry);
    _orientation.addStatusListener((status) {
      if (status == AnimationStatus.completed ||
          status == AnimationStatus.dismissed) {
        if (_pendingOrientation == null) _syncSecondary();
        _syncProperties();
        _syncCollapse();
      }
    });
    _propertyPlacementAnimation.addListener(_trackGeometry);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // A viewport resize can move the toolbar without a widget update.
    MediaQuery.sizeOf(context);
    _trackGeometry();
  }

  @override
  void dispose() {
    _collapseAnimation.dispose();
    _primaryLayoutAnimation.dispose();
    _geometryPulse.dispose();
    _primaryScroll.dispose();
    _secondaryScroll.dispose();
    _orientation.dispose();
    _dockTravel.dispose();
    _propertiesAnimation.dispose();
    _secondaryAnimation.dispose();
    _propertyPlacementAnimation.dispose();
    _propertySwitchAnimation.dispose();
    _propertyGeometryChanges.dispose();
    _propertyFocusScope.dispose();
    super.dispose();
  }

  void _invalidateGeometry() => widget.geometry?.invalidate();

  // Measure the rendered surface as the layout settles.
  void _trackGeometry() {
    if (widget.geometry == null) {
      _geometryPulse.stop();
      return;
    }
    // Setting the start value already notifies the geometry listener.
    _geometryPulse.forward(from: 0);
  }

  void _trackDragGeometry() {
    // One pulse invalidates siblings before every layout. Keep processing
    // each pointer's position and edge crossing, without restarting the
    // animation for every sample received between frames.
    if (!_geometryPulse.isAnimating) _trackGeometry();
  }

  void _setDock(String dock) {
    if (dock == (_pendingDock ?? _dock)) return;
    _orientation.stop();
    _pendingDock = dock;
    _rowRelocating = true;
    // Retain the current attachment through its whole exit. Only after both
    // auxiliary layers disappear may the toolbar change axis/attachment side.
    _syncProperties();
    _syncSecondary();
  }

  void _syncProperties() {
    final stable =
        _pendingDock == null &&
        _pendingOrientation == null &&
        !_orientation.isAnimating &&
        !_dockTravel.isAnimating &&
        !_dockTravelQueued &&
        !_secondaryAnimation.isAnimating &&
        _collapseAnimation.value == 0 &&
        !_rowRelocating;
    final target = widget.properties != null && !widget.collapsed && stable
        ? 1.0
        : 0.0;
    if (target == 0) {
      if (_propertiesAnimation.value > 0 &&
          _propertiesAnimation.status != AnimationStatus.reverse) {
        _propertiesAnimation.animateBack(0, curve: Curves.easeInOutCubic);
      }
    } else if (_propertiesAnimation.value < 1 &&
        _propertiesAnimation.status != AnimationStatus.forward) {
      _propertiesAnimation.animateTo(1, curve: Curves.easeOutCubic);
    }
  }

  void _commitDock() {
    final dock = _pendingDock;
    if (dock == null) return;
    _pendingDock = null;
    _dock = dock;
    final target = _vertical ? 1.0 : 0.0;
    final before = _vertical ? _dock == 'right' : _dock == 'bottom';
    final axisChanges = _orientation.value != target;
    _pendingRowBefore =
        before != (_vertical ? _verticalBefore : _horizontalBefore)
        ? before
        : null;
    _pendingOrientation = axisChanges ? target : null;
    _rowRelocating = _pendingRowBefore != null || axisChanges;
  }

  void _commitStructure() {
    if (_pendingDock != null) {
      if (_propertiesAnimation.value > 0) return;
      _commitDock();
    }
    if (_pendingRowBefore case final before?) {
      if (_vertical) {
        _verticalBefore = before;
      } else {
        _horizontalBefore = before;
      }
      _pendingRowBefore = null;
    }
    if (_pendingOrientation case final target?) {
      _pendingOrientation = null;

      _orientation.animateTo(
        target,
        duration: _orientation.duration,
        curve: Curves.easeInOutCubic,
      );
    }
    if (_dockTravelQueued) {
      _dockTravelQueued = false;

      _dockTravel.forward(from: 0);
    }
  }

  double get _secondaryTarget =>
      widget.secondaryChildren.isEmpty ||
          widget.collapsed ||
          _collapseAnimation.value > 0
      ? 0
      : 1;

  void _syncCollapse() {
    final target = widget.collapsed ? 1.0 : 0.0;

    if (target == 0) {
      if ((_collapseAnimation.value > 0 ||
              _collapseAnimation.status == AnimationStatus.forward) &&
          _collapseAnimation.status != AnimationStatus.reverse) {
        _collapseAnimation.reverse();
      }
    } else if (_propertiesAnimation.value == 0 &&
        _secondaryAnimation.value == 0 &&
        // Finish slot/length changes before the intact-shell glyph fade.
        !_primaryLayoutAnimation.isAnimating &&
        !_orientation.isAnimating &&
        _pendingDock == null &&
        _pendingOrientation == null &&
        (_collapseAnimation.value < 1 ||
            _collapseAnimation.status == AnimationStatus.reverse) &&
        _collapseAnimation.status != AnimationStatus.forward) {
      _collapseAnimation.forward();
    }
  }

  double get _collapseGeometry => const Interval(
    .4,
    1,
    curve: Curves.easeInOutCubic,
  ).transform(_collapseAnimation.value);

  Size _ballSize(Size available) =>
      Size.square(math.min(44, math.min(available.width, available.height)));

  Size _visibleSize(Size expanded, Size available) =>
      Size.lerp(expanded, _ballSize(available), _collapseGeometry)!;

  void _secondaryStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed) {
      _commitStructure();
      _syncSecondary();
    } else if (status == AnimationStatus.completed) {
      _rowRelocating = false;
    }
    _syncProperties();
    _syncCollapse();
  }

  void _syncSecondary() {
    if (_secondaryAnimation.value == 0) _commitStructure();
    final restructuring =
        _pendingDock != null ||
        _pendingRowBefore != null ||
        _pendingOrientation != null ||
        _orientation.isAnimating ||
        _dockTravel.isAnimating ||
        _dockTravelQueued;
    final target = restructuring ? 0.0 : _secondaryTarget;
    if (!restructuring && target == 0 && _secondaryAnimation.value == 0) {
      _rowRelocating = false;
    }
    if (target == 0) {
      if ((_secondaryAnimation.value > 0 || _secondaryAnimation.isAnimating) &&
          _secondaryAnimation.status != AnimationStatus.reverse) {
        _secondaryAnimation.animateBack(0, curve: Curves.easeInOutCubic);
      }
    } else if (_secondaryAnimation.status != AnimationStatus.forward &&
        (_secondaryAnimation.value < 1 || _secondaryAnimation.isAnimating)) {
      _secondaryAnimation.animateTo(1, curve: Curves.easeInOutCubic);
    }
    _syncProperties();
  }

  @override
  void didUpdateWidget(FloatingToolbar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.properties != null &&
        widget.properties == null &&
        _propertiesAnimation.isDismissed) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            widget.properties == null &&
            _propertiesAnimation.isDismissed) {
          widget.onPropertiesDismissed?.call();
        }
      });
    }
    if (oldWidget.properties != null &&
        widget.properties != null &&
        oldWidget.properties!.key != widget.properties!.key) {
      _propertyFocusScope.unfocus();
      _anchorFrom = _anchorOffset;

      _propertySwitchAnimation.forward(from: 0);
    }
    _syncPrimaryLayout(oldWidget);
    // A parent rebuild alone does not move the surface. Pulsing geometry
    // would rebuild every listening panel for the full travel duration.
    if (oldWidget.geometry != widget.geometry ||
        oldWidget.position != widget.position ||
        oldWidget.dock != widget.dock ||
        oldWidget.collapsed != widget.collapsed ||
        oldWidget.cellExtent != widget.cellExtent ||
        oldWidget.scale != widget.scale ||
        oldWidget.children.length != widget.children.length ||
        oldWidget.secondaryChildren.length != widget.secondaryChildren.length ||
        (oldWidget.header == null) != (widget.header == null)) {
      _trackGeometry();
    }
    if (widget.secondaryChildren.isNotEmpty) {
      _retainedSecondary = widget.secondaryChildren;
    }
    _syncSecondary();
    if (widget.properties != null) {
      _retainedPropertiesMaxWidth = widget.propertiesMaxWidth;
      _retainedPropertiesMaxHeight = widget.propertiesMaxHeight;
      _retainedProperties = widget.properties;
    }
    _syncProperties();

    if (!_dragging &&
        (oldWidget.position != widget.position ||
            oldWidget.dock != widget.dock)) {
      final position = _validPosition(widget.position);
      // Saving this same drag must not change its animation pivot.
      if (position == _position &&
          _validDock(widget.dock) == (_pendingDock ?? _dock)) {
        _syncCollapse();
        return;
      }
      final dock = _validDock(widget.dock);
      final from = _renderedRelative;
      final target = position ?? _positionForDock(dock);
      _dockTravel.stop();
      _dockTravel.value = 0;
      _dockTravelFrom = from;
      _dockTravelTarget = target;
      _dockTravelQueued = from != target;
      if (!_dockTravelQueued) _dockTravelFrom = _dockTravelTarget = null;
      _position = position;
      _lastDragPoint = null;
      _setDock(dock);
      if (_pendingDock == null &&
          _pendingOrientation == null &&
          _pendingRowBefore == null) {
        _commitStructure();
      }
    }
    _syncCollapse();
  }

  Offset get _defaultPosition => _positionForDock(_dock);

  Offset _positionForDock(String dock) => switch (dock) {
    'bottom' => const Offset(.5, 1),
    'left' => const Offset(0, .45),
    'right' => const Offset(1, .45),
    _ => Offset(.5, _defaultTopFraction),
  };

  Offset get _renderedRelative {
    final from = _dockTravelFrom;
    if (from == null) return _position ?? _defaultPosition;
    return Offset.lerp(
      from,
      _dockTravelTarget,
      Curves.easeInOutCubic.transform(_dockTravel.value),
    )!;
  }

  void _interruptDockTravel() {
    if (_dockTravelFrom == null) return;
    _position = _renderedRelative;
    _dockTravel.stop();
    _dockTravelQueued = false;
    _dockTravelFrom = _dockTravelTarget = null;
  }

  bool get _vertical => _dock == 'left' || _dock == 'right';

  double get _primaryProgress =>
      Curves.easeOutCubic.transform(_primaryLayoutAnimation.value);
  double get _primaryCount =>
      ui.lerpDouble(_primaryCountFrom, _primaryCountTo, _primaryProgress)!;
  double get _axisCount =>
      ui.lerpDouble(_axisCountFrom, _axisCountTo, _primaryProgress)!;
  double get _buttonExtent =>
      ui.lerpDouble(_buttonExtentFrom, _buttonExtentTo, _primaryProgress)!;
  double get _density => ui.lerpDouble(_scaleFrom, _scaleTo, _primaryProgress)!;
  double get _rowPadding => 12 * _density;
  bool get _primaryActionsMoving =>
      _orientation.isAnimating ||
      _primaryLayoutAnimation.isAnimating ||
      widget.collapsed ||
      _collapseAnimation.value > 0;

  Object _cellBaseIdentity(Widget child, int index) =>
      child.key ??
      switch (child) {
        InputToolButton(:final label) => ('input-tool', label),
        ToolButton(:final label) => ('tool-action', label),
        IconButton(tooltip: final String label) => ('icon-action', label),
        _ => ('position', index),
      };

  Object _cellIdentity(List<Widget> items, int index) {
    final base = _cellBaseIdentity(items[index], index);
    // Repeated labels are valid; keep each occurrence in its own grid cell.
    var occurrence = 0;
    for (var i = 0; i < index; i++) {
      if (_cellBaseIdentity(items[i], i) == base) occurrence++;
    }
    return (base, occurrence);
  }

  double get _secondaryCount =>
      ui.lerpDouble(_secondaryCountFrom, _secondaryCountTo, _primaryProgress)!;

  double _slot(Map<Object, double> from, Object id, int index) => ui.lerpDouble(
    from[id] ?? index.toDouble(),
    index.toDouble(),
    _primaryProgress,
  )!;

  void _syncPrimaryLayout(FloatingToolbar oldWidget) {
    List<Widget> ordered(List<Widget> cells, bool reverse) =>
        reverse ? cells.reversed.toList() : cells;
    final before = ordered(oldWidget.children, oldWidget.reversed);
    final after = ordered(widget.children, widget.reversed);
    final oldSecond = ordered(oldWidget.secondaryChildren, oldWidget.reversed);
    final newSecond = ordered(widget.secondaryChildren, widget.reversed);
    bool unchanged(List<Widget> a, List<Widget> b) =>
        a.length == b.length &&
        Iterable<int>.generate(a.length)
            .every((i) => _cellIdentity(a, i) == _cellIdentity(b, i));
    if (unchanged(before, after) &&
        unchanged(oldSecond, newSecond) &&
        oldWidget.cellExtent == widget.cellExtent &&
        oldWidget.scale == widget.scale) {
      return;
    }
    Map<Object, double> positions(
      List<Widget> cells,
      Map<Object, double> from,
    ) {
      final result = <Object, double>{};
      for (var i = 0; i < cells.length; i++) {
        final id = _cellIdentity(cells, i);
        result[id] = _slot(from, id, i);
      }
      return result;
    }

    _primaryFrom = positions(before, _primaryFrom);
    // Opening/closing a whole row already has its own reveal animation.
    // Only interpolate slots when the row itself stays on screen.
    if (oldSecond.isEmpty || newSecond.isEmpty) {
      final visible = newSecond.isEmpty ? oldSecond : newSecond;
      _secondaryFrom = positions(visible, const {});
      _secondaryCountFrom = _secondaryCountTo = visible.length.toDouble();
    } else {
      _secondaryFrom = positions(oldSecond, _secondaryFrom);
      _secondaryCountFrom = _secondaryCount;
      _secondaryCountTo = newSecond.length.toDouble();
    }
    _gridFromLimits = _lastGridLimits;
    _gridFromLengths = _lastGridLengths;
    _primaryCountFrom = _primaryCount;
    _axisCountFrom = _axisCount;
    _buttonExtentFrom = _buttonExtent;
    _primaryCountTo = after.length.toDouble();
    _axisCountTo = math
        .min(11, math.max(after.length, widget.secondaryChildren.length - 1))
        .toDouble();
    _buttonExtentTo = widget.cellExtent;
    _scaleFrom = _density;
    _scaleTo = widget.scale;
    _primaryLayoutAnimation.stop();
    _primaryLayoutAnimation.forward(from: 0);
  }

  Size _size(
    Size available,
    double buttonExtent, {
    double? progress,
    double? secondaryProgress,
    bool includeCollapse = true,
  }) {
    // Reserve the larger row even while folded, so expanding the second row
    // does not change length. Scroll only when the available screen is shorter.
    final thickness =
        (buttonExtent + _rowPadding) *
        (1 + (secondaryProgress ?? _secondaryAnimation.value));
    double snappedLength(
      double limit,
      double count,
      double extent,
      double scale,
    ) {
      final padding = 12 * scale;
      final length = (count + 1) * extent + padding;
      if (limit < extent + padding) return math.min(length, limit);
      final columns = ((limit - padding) / extent + 1e-8).floor();
      return math.min(length, columns * extent + padding);
    }

    double gridLength(double limit, {required bool horizontal}) {
      final target = snappedLength(
        limit,
        _axisCountTo,
        _buttonExtentTo,
        _scaleTo,
      );
      if (!_primaryLayoutAnimation.isAnimating) return target;
      final oldLimit = horizontal
          ? _gridFromLimits?.width
          : _gridFromLimits?.height;
      final oldLength = horizontal
          ? _gridFromLengths?.width
          : _gridFromLengths?.height;
      final start = oldLimit == limit && oldLength != null
          ? oldLength
          : snappedLength(limit, _axisCountFrom, _buttonExtentFrom, _scaleFrom);
      // Quantize endpoints only: flooring the interpolated cell size would
      // abruptly drop a whole column midway through a narrow density change.
      return ui.lerpDouble(start, target, _primaryProgress)!;
    }

    final horizontalLength = gridLength(available.width, horizontal: true);
    final verticalLimit = math.max(0.0, available.height - _headerHeight);
    final verticalLength = gridLength(verticalLimit, horizontal: false);
    if (progress == null && secondaryProgress == null) {
      _lastGridLimits = Size(available.width, verticalLimit);
      _lastGridLengths = Size(horizontalLength, verticalLength);
    }

    final body = Size.lerp(
      Size(horizontalLength, thickness),
      Size(thickness, verticalLength),
      progress ?? _orientation.value,
    )!;
    final t = progress ?? _orientation.value;
    if (_axisMorph && t > 0 && t < 1) {
      final row = buttonExtent + _rowPadding;
      final hSlots = math.max(0.0, (horizontalLength - row) / buttonExtent);
      final vSlots = math.max(0.0, (verticalLength - row) / buttonExtent);
      // One scalar axial capacity drives both projections. Interpolating width
      // and height independently makes the row's own axis leave its surface.
      final slots = math
          .min(
            ui.lerpDouble(hSlots, vSlots, t)!,
            math.min(
              (available.width - row) / (buttonExtent * (1 - t)),
              (available.height - row) / (buttonExtent * t),
            ),
          )
          .clamp(0.0, _axisCount);
      final expanded = Size(
        math.min(available.width, row + slots * buttonExtent * (1 - t)),
        math.min(available.height, row + slots * buttonExtent * t),
      );
      return includeCollapse ? _visibleSize(expanded, available) : expanded;
    }
    final expanded = Size(
      math.min(available.width, body.width),
      math.min(available.height, body.height + _headerHeight),
    );
    return includeCollapse ? _visibleSize(expanded, available) : expanded;
  }

  bool get _axisMorph =>
      _orientation.isAnimating &&
      _secondaryAnimation.value <= .001 &&
      _collapseAnimation.value == 0 &&
      widget.header == null;

  Size _handleSize(Size size, {double? progress}) {
    final w = math.max(0.0, size.width - 8 * _density);
    final h = math.max(0.0, size.height - 8 * _density - _headerHeight);
    final extent = _buttonExtent;
    return Size.lerp(
      Size(math.min(extent, w), math.min(extent, h)),
      Size(math.min(extent, w), math.min(extent, h)),
      progress ?? _orientation.value,
    )!;
  }

  Offset _handleInset(
    double extent, {
    double? progress,
    bool finalPlacement = false,
  }) {
    final t = progress ?? _orientation.value;
    final extra =
        (finalPlacement ? _secondaryTarget : _secondaryAnimation.value) *
        (extent + _rowPadding);
    final intendedDock = _pendingDock ?? _dock;
    final beforeX = finalPlacement ? intendedDock == 'right' : _verticalBefore;
    final beforeY = finalPlacement
        ? intendedDock == 'bottom'
        : _horizontalBefore;
    return Offset(
      _rowPadding / 2 + (beforeX ? extra * t : 0),
      _rowPadding / 2 + _headerHeight + (beforeY ? extra * (1 - t) : 0),
    );
  }

  String _edgeNear(Offset point, Size available) {
    final distances = {
      'top': point.dy.clamp(0.0, available.height),
      'bottom': (available.height - point.dy).clamp(0.0, available.height),
      'left': point.dx.clamp(0.0, available.width),
      'right': (available.width - point.dx).clamp(0.0, available.width),
    };
    final current = _pendingDock ?? _dock;
    var nearest = current;
    for (final edge in distances.keys) {
      if (distances[edge]! < distances[nearest]!) nearest = edge;
    }
    // Corners belong to two edges. Keep the current edge until the other is
    // clearly closer rather than rotating on every tiny pointer movement.
    final hysteresis = math.min(
      28.0,
      math.min(available.width, available.height) * .08,
    );
    return distances[current]! - distances[nearest]! > hysteresis
        ? nearest
        : current;
  }

  Offset _dragAnchor(
    Size size,
    Offset handleInset,
    Size handleSize,
    double orientation,
  ) {
    final grab = _surfaceGrab;
    if (grab != null) {
      return Offset(
        ui.lerpDouble(grab.dx, grab.dy, orientation)! * size.width,
        ui.lerpDouble(grab.dy, grab.dx, orientation)! * size.height,
      );
    }
    return handleInset +
        Offset(
          _gripFraction.dx * handleSize.width,
          _gripFraction.dy * handleSize.height,
        );
  }

  bool _beginSurfaceDrag(int pointer, Offset global) {
    final surface = _surfaceKey.currentContext?.findRenderObject();
    if (_dragging ||
        widget.collapsed ||
        surface is! RenderBox ||
        !surface.hasSize ||
        surface.size.isEmpty) {
      return false;
    }
    final point = surface.globalToLocal(global);
    final x = (point.dx / surface.size.width).clamp(0.0, 1.0);
    final y = (point.dy / surface.size.height).clamp(0.0, 1.0);
    _surfaceGrab = _vertical ? Offset(y, x) : Offset(x, y);
    _interruptDockTravel();
    _dragStartPosition = _position;
    _dragStartDock = _pendingDock ?? _dock;
    _dragPointer = pointer;
    return true;
  }

  void _moveDrag(Offset point, Size available, double buttonExtent) {
    if (!_dragging) return;
    _trackDragGeometry();
    final current = _position ?? _defaultPosition;
    setState(() {
      _lastDragPoint = point;
      _setDock(_edgeNear(point, available));
      final intendedDock = _pendingDock ?? _dock;
      final target = intendedDock == 'left' || intendedDock == 'right'
          ? 1.0
          : 0.0;
      final size = _size(
        available,
        buttonExtent,
        progress: target,
        secondaryProgress: _secondaryTarget,
      );
      final handle = _handleSize(size, progress: target);
      final inset = _handleInset(
        buttonExtent,
        progress: target,
        finalPlacement: true,
      );
      // Preserve the grabbed point while the surface changes orientation.
      final origin = point - _dragAnchor(size, inset, handle, target);
      final travel = Offset(
        available.width - size.width,
        available.height - size.height,
      );
      _position = Offset(
        travel.dx == 0 ? current.dx : (origin.dx / travel.dx).clamp(0.0, 1.0),
        travel.dy == 0 ? current.dy : (origin.dy / travel.dy).clamp(0.0, 1.0),
      );
    });
  }

  void _finishDrag() {
    if (!_dragging) return;
    final placement = ToolbarPlacement(
      position: _position ?? _defaultPosition,
      dock: _pendingDock ?? _dock,
    );
    _trackGeometry();
    setState(() => _dragPointer = null);
    _dragStartDock = null;
    widget.onPlacementChanged(placement);
  }

  void _cancelDrag() {
    if (!_dragging) return;
    _trackGeometry();
    setState(() {
      _dragPointer = null;
      _position = _dragStartPosition;
      _lastDragPoint = null;
      _setDock(_dragStartDock!);
    });
    _dragStartDock = null;
  }

  void _cancelBubbleDrag() {
    if (_bubbleDragStart == null) return;
    _trackGeometry();
    setState(() {
      _bubblePosition = _bubbleDragStart!;
      _bubbleDragStart = null;
    });
  }

  Rect _axisViewport(RenderBox surface) {
    final viewport =
        _primaryViewportKey.currentContext!.findRenderObject()! as RenderBox;
    return MatrixUtils.transformRect(
      viewport.getTransformTo(surface),
      Offset.zero & viewport.size,
    );
  }

  double _axisOpacity(Offset center, Rect viewport, double t) {
    final scale = math.sqrt((1 - t) * (1 - t) + t * t);
    final clearance = math.min(
      math.min(center.dx - viewport.left, viewport.right - center.dx),
      math.min(center.dy - viewport.top, viewport.bottom - center.dy),
    );
    return ((clearance - toolbarHighlightRadius * _density * scale) /
            _axisCellFadeMargin)
        .clamp(0.0, 1.0);
  }

  double _axisCellOpacity(RenderBox cell, double t) {
    final surface =
        _surfaceKey.currentContext!.findRenderObject()! as RenderBox;
    final center = cell.localToGlobal(
      cell.size.center(Offset.zero),
      ancestor: surface,
    );
    return _axisOpacity(center, _axisViewport(surface), t);
  }

  // Both the continuous terminal cap and every actually painted cell fit the
  // same laid-out bounds. No rectangular intersection can shear a rounded end.
  Path _axisSurfacePath(Size size, double extent, double t) {
    final surface =
        _surfaceKey.currentContext!.findRenderObject()! as RenderBox;
    final grid =
        _primaryGridKey.currentContext!.findRenderObject()! as RenderBox;
    final grip =
        _gripGeometryKey.currentContext!.findRenderObject()! as RenderBox;
    final viewport = _axisViewport(surface);
    final radius = math.min(
      (extent + _rowPadding) / 2,
      math.min(size.width, size.height) / 2,
    );
    Offset contained(Offset p) {
      final u = Offset(1 - t, t);
      final lower = math.max((radius - p.dx) / u.dx, (radius - p.dy) / u.dy);
      final upper = math.min(
        (size.width - radius - p.dx) / u.dx,
        (size.height - radius - p.dy) / u.dy,
      );
      if (lower <= upper) return p + u * 0.0.clamp(lower, upper);
      return Offset(
        p.dx.clamp(radius, size.width - radius),
        p.dy.clamp(radius, size.height - radius),
      );
    }

    final start = contained(
      grip.localToGlobal(grip.size.center(Offset.zero), ancestor: surface),
    );
    final end = Offset(size.width - radius, size.height - radius);
    var path = _roundChannel(start, end, radius);
    Offset? firstVisible, lastVisible;
    for (var i = 0; i < widget.children.length; i++) {
      final center = grid.localToGlobal(
        Offset(extent / 2 + i * extent * (1 - t), extent / 2 + i * extent * t),
        ancestor: surface,
      );
      if (_axisOpacity(center, viewport, t) > 0) {
        firstVisible ??= contained(center);
        lastVisible = contained(center);
      }
    }
    if (firstVisible != null && lastVisible != null) {
      path = Path.combine(
        PathOperation.union,
        path,
        _roundChannel(start, firstVisible, radius),
      );
      path = Path.combine(
        PathOperation.union,
        path,
        _roundChannel(firstVisible, lastVisible, radius),
      );
    }
    return path;
  }

  @override
  Widget build(BuildContext context) => Listener(
    // A row may unmount during rotation. The persistent hit-test ancestor,
    // not the admitting button, owns motion and release for this pointer.
    onPointerMove: (event) {
      if (event.pointer == _dragPointer) _updateDrag(event.position);
    },
    onPointerUp: (event) {
      if (event.pointer == _dragPointer) _finishDrag();
    },
    onPointerCancel: (event) {
      if (event.pointer == _dragPointer) _cancelDrag();
    },
    child: LayoutBuilder(
      builder: (context, constraints) {
        final buttonExtent = _buttonExtent;
        final margin = Offset(
          math.min(8, constraints.maxWidth / 2),
          math.min(8, constraints.maxHeight / 2),
        );
        final available = Size(
          math.max(0, constraints.maxWidth - margin.dx * 2),
          math.max(0, constraints.maxHeight - margin.dy * 2),
        );
        if (available.isEmpty) return const SizedBox.shrink();
        final expandedSize = _size(
          available,
          buttonExtent,
          includeCollapse: false,
        );
        final size = _visibleSize(expandedSize, available);
        final ballSize = _ballSize(available);
        final collapse = _collapseGeometry;
        final radius = ui.lerpDouble(
          toolbarCornerRadius * _density,
          22,
          collapse,
        )!;
        final expandedOpacity =
            1 -
            const Interval(
              0,
              .4,
              curve: Curves.easeOutCubic,
            ).transform(_collapseAnimation.value);
        final bubbleOpacity = const Interval(
          .8,
          1,
          curve: Curves.easeOutCubic,
        ).transform(_collapseAnimation.value);
        final expandedInteractive =
            !widget.collapsed && _collapseAnimation.value == 0;
        final bubbleInteractive =
            widget.collapsed && _collapseAnimation.value == 1;
        final handleSize = _handleSize(expandedSize);
        final vertical = _vertical;
        final travel = Offset(
          math.max(0, available.width - size.width),
          math.max(0, available.height - size.height),
        );
        final expandedTravel = Offset(
          math.max(0, available.width - expandedSize.width),
          math.max(0, available.height - expandedSize.height),
        );
        // Only the unsaved Android default starts below the status bar.
        // Saved coordinates and every drag still use the full window bounds.
        _defaultTopFraction =
            Theme.of(context).platform == TargetPlatform.android &&
                expandedTravel.dy > 0
            ? (MediaQuery.paddingOf(context).top / expandedTravel.dy).clamp(
                0.0,
                1.0,
              )
            : 0;
        final relative = _renderedRelative;
        final handleInset = _handleInset(buttonExtent);
        final Offset expandedOrigin;
        if (_lastDragPoint != null &&
            (_dragging || _orientation.isAnimating || _rowRelocating)) {
          final anchor = _dragAnchor(
            expandedSize,
            handleInset,
            handleSize,
            _orientation.value,
          );
          expandedOrigin = Offset(
            (_lastDragPoint!.dx - anchor.dx).clamp(0.0, expandedTravel.dx),
            (_lastDragPoint!.dy - anchor.dy).clamp(0.0, expandedTravel.dy),
          );
        } else {
          expandedOrigin = Offset(
            relative.dx * expandedTravel.dx,
            relative.dy * expandedTravel.dy,
          );
        }
        final ballTravel = Offset(
          math.max(0, available.width - ballSize.width),
          math.max(0, available.height - ballSize.height),
        );
        if (_collapseAnimation.value == 0) {
          _bubblePosition = Offset(
            ballTravel.dx == 0
                ? 0
                : ((expandedOrigin.dx +
                              expandedSize.width / 2 -
                              ballSize.width / 2) /
                          ballTravel.dx)
                      .clamp(0, 1),
            ballTravel.dy == 0
                ? 0
                : ((expandedOrigin.dy +
                              expandedSize.height / 2 -
                              ballSize.height / 2) /
                          ballTravel.dy)
                      .clamp(0, 1),
          );
        }
        final origin = Offset.lerp(
          expandedOrigin,
          Offset(
            _bubblePosition.dx * ballTravel.dx,
            _bubblePosition.dy * ballTravel.dy,
          ),
          collapse,
        )!;
        final anchorX = (_anchorOffset?.dx ?? size.width / 2).clamp(
          0.0,
          size.width,
        );
        final anchorY = (_anchorOffset?.dy ?? size.height / 2).clamp(
          0.0,
          size.height,
        );
        if (widget.properties != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            final anchor = widget.propertyAnchorKey?.currentContext
                ?.findRenderObject();
            final surface = _surfaceKey.currentContext?.findRenderObject();
            if (anchor is RenderBox &&
                anchor.attached &&
                anchor.hasSize &&
                surface is RenderBox &&
                surface.attached &&
                surface.hasSize) {
              final offset = surface.globalToLocal(
                anchor.localToGlobal(anchor.size.center(Offset.zero)),
              );
              if (_anchorTarget == null ||
                  (offset - _anchorTarget!).distance > .1) {
                setState(() {
                  if (!_propertySwitchAnimation.isAnimating) {
                    _anchorFrom = offset;
                  }
                  _anchorTarget = offset;
                });
              }
            }
          });
        }
        final devicePixelRatio = MediaQuery.devicePixelRatioOf(context);
        final glass = NoteGlassSurface.backgroundOf(context);
        final border = NoteGlassSurface.borderOf(context);
        final toolbarRect = Rect.fromLTWH(
          origin.dx + margin.dx,
          origin.dy + margin.dy,
          size.width,
          size.height,
        );
        final padding = MediaQuery.paddingOf(context);
        final panelInsets = EdgeInsets.fromLTRB(
          padding.left + margin.dx,
          padding.top + margin.dy,
          padding.right + margin.dx,
          padding.bottom + margin.dy,
        );
        final below =
            constraints.maxHeight -
            panelInsets.bottom -
            toolbarRect.bottom -
            _propertyGap;
        final above = toolbarRect.top - panelInsets.top - _propertyGap;
        final placeBelow =
            _dock != 'bottom' && below >= math.min(320, above) ||
            _dock == 'bottom' && above < math.min(320, below);
        final sideSpace = _dock == 'right'
            ? toolbarRect.left - panelInsets.left - _propertyGap
            : constraints.maxWidth -
                  panelInsets.right -
                  toolbarRect.right -
                  _propertyGap;
        final sideProperties = vertical && sideSpace >= 200;
        final propertyWidth = math.min(
          _retainedPropertiesMaxWidth,
          sideProperties
              ? sideSpace
              : math.max(0.0, constraints.maxWidth - panelInsets.horizontal),
        );
        final propertyMaxHeight = math.min(
          _retainedPropertiesMaxHeight,
          math.max(
            0.0,
            sideProperties
                ? constraints.maxHeight - panelInsets.vertical
                : (placeBelow ? below : above),
          ),
        );
        final propertiesVisible =
            (_propertiesAnimation.value > 0 || widget.properties != null) &&
            _collapseAnimation.value == 0 &&
            propertyMaxHeight > 0;
        final connectedProperties = _retainedProperties != null;
        final propertyAlignment = sideProperties
            ? (_dock == 'right' ? Alignment.centerRight : Alignment.centerLeft)
            : (placeBelow ? Alignment.topCenter : Alignment.bottomCenter);
        final buttons = widget.reversed
            ? widget.children.reversed.toList()
            : widget.children;
        final secondary = _secondaryAnimation.value == 0
            ? <Widget>[]
            : widget.reversed
            ? _retainedSecondary.reversed.toList()
            : _retainedSecondary;
        final extraRow = _secondaryAnimation.value;
        final t = _orientation.value;
        final rowExtent = buttonExtent + _rowPadding;
        final rowInset = _rowPadding / 2;
        Widget scaleButton(Widget child) {
          if (_density == 1) return child;
          return OverflowBox(
            minWidth: 0,
            minHeight: 0,
            maxWidth: buttonExtent / _density,
            maxHeight: buttonExtent / _density,
            child: Transform.scale(scale: _density, child: child),
          );
        }

        final surfaceClipper = _ToolbarSurfaceClipper(
          radius: radius,
          axisPath: _axisMorph
              ? (size) => _axisSurfacePath(size, buttonExtent, t)
              : null,
        );
        final mainX = _verticalBefore ? extraRow * rowExtent * t : 0.0;
        final mainY = _horizontalBefore ? extraRow * rowExtent * (1 - t) : 0.0;
        final secondX = _verticalBefore ? 0.0 : rowExtent * t;
        final secondY = _horizontalBefore ? 0.0 : rowExtent * (1 - t);
        // Both rows keep the same fixed 44/48 pitch. The secondary row packs
        // against the end of its bounded viewport, so all spare room stays on
        // the leading side and the last cell lines up with the primary row's
        // end (Settings under More in the normal layout).
        Widget actionRow(List<Widget> items, String key) {
          final secondaryRow = key == 'toolbar-secondary-actions';
          final from = secondaryRow ? _secondaryFrom : _primaryFrom;
          final count = secondaryRow ? _secondaryCount : _primaryCount;
          final ids = [
            for (var i = 0; i < items.length; i++) _cellIdentity(items, i),
          ];
          final intervals = math.max(0, count - 1);
          final width = buttonExtent + intervals * buttonExtent * (1 - t);
          final height = buttonExtent + intervals * buttonExtent * t;
          return SizedBox(
            key: secondaryRow ? _secondaryViewportKey : _primaryViewportKey,
            child: LayoutBuilder(
              builder: (context, viewport) {
                final desiredSpare = secondaryRow
                    ? 0.0
                    : math.max(0.0, _axisCount - count);
                final xRoom = t < 1
                    ? (viewport.maxWidth - width) / (buttonExtent * (1 - t))
                    : double.infinity;
                final yRoom = t > 0
                    ? (viewport.maxHeight - height) / (buttonExtent * t)
                    : double.infinity;
                final spare = math.max(
                  0.0,
                  math.min(desiredSpare, math.min(xRoom, yRoom)),
                );
                // The scroll child is unbounded, so end alignment must use the
                // bounded viewport measured here. When the row overflows, the
                // leading inset collapses and the row keeps independent scroll.
                final viewportExtent = vertical
                    ? viewport.maxHeight
                    : viewport.maxWidth;
                final contentExtent = vertical ? height : width;
                if (!secondaryRow &&
                    LibraryControls.phone(context) &&
                    !_axisMorph &&
                    !_primaryActionsMoving &&
                    !_rowRelocating) {
                  final selected = items
                      .whereType<InputToolButton>()
                      .where((item) => item.pencilSelected)
                      .firstOrNull;
                  final sourceKey = widget.propertyAnchorKey ?? selected?.key;
                  final position = (sourceKey, widget.reversed, vertical);
                  if (_phoneSelectionPosition != position) {
                    _phoneSelectionPosition = position;
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      final key = sourceKey;
                      if (mounted &&
                          _phoneSelectionPosition == position &&
                          key is GlobalKey &&
                          key.currentContext != null &&
                          _primaryScroll.hasClients) {
                        final source = key.currentContext!.findRenderObject();
                        final viewport = source == null
                            ? null
                            : RenderAbstractViewport.maybeOf(source);
                        if (source is RenderBox && viewport is RenderBox) {
                          final viewportBox = viewport as RenderBox;
                          final sourceBounds = MatrixUtils.transformRect(
                            source.getTransformTo(viewport),
                            Offset.zero & source.size,
                          );
                          final visible = Offset.zero & viewportBox.size;
                          if (sourceBounds.left < visible.left - .1 ||
                              sourceBounds.top < visible.top - .1 ||
                              sourceBounds.right > visible.right + .1 ||
                              sourceBounds.bottom > visible.bottom + .1) {
                            _primaryScroll.position.ensureVisible(
                              source,
                              alignment: .5,
                            );
                          }
                        }
                      }
                    });
                  }
                } else if (!secondaryRow) {
                  _phoneSelectionPosition = null;
                }
                final leading = secondaryRow
                    ? math.max(0.0, viewportExtent - contentExtent)
                    : 0.0;
                final controller = secondaryRow
                    ? _secondaryScroll
                    : _primaryScroll;
                final pinnedIndex = widget.reversed ? 0 : items.length - 1;
                final pinLast =
                    !secondaryRow &&
                    LibraryControls.phone(context) &&
                    !_axisMorph &&
                    !_primaryLayoutAnimation.isAnimating &&
                    items.length > 1 &&
                    items[pinnedIndex].key == const ValueKey('toolbar-more') &&
                    contentExtent > viewportExtent + .01 &&
                    viewportExtent >= buttonExtent * 2;
                double slot(int i) =>
                    _slot(from, ids[i], i) +
                    (i == items.length - 1 ? spare : 0) -
                    (pinLast && widget.reversed ? 1 : 0);
                final scrollView = SingleChildScrollView(
                  key: ValueKey(key),
                  primary: false,
                  padding: vertical
                      ? EdgeInsets.only(top: leading)
                      : EdgeInsets.only(left: leading),
                  physics: _ToolbarGridPhysics(buttonExtent),
                  controller: controller,
                  scrollDirection: vertical ? Axis.vertical : Axis.horizontal,
                  child: SizedBox(
                    key: key == 'toolbar-actions' ? _primaryGridKey : null,
                    width:
                        width +
                        spare * buttonExtent * (1 - t) -
                        (pinLast ? buttonExtent * (1 - t) : 0),
                    height:
                        height +
                        spare * buttonExtent * t -
                        (pinLast ? buttonExtent * t : 0),
                    child: Stack(
                      children: [
                        for (var i = 0; i < items.length; i++)
                          if (!pinLast || i != pinnedIndex)
                            Positioned(
                              left: slot(i) * buttonExtent * (1 - t),
                              top: slot(i) * buttonExtent * t,
                              width: buttonExtent,
                              height: buttonExtent,
                              // Loosen the grid cell's tight 44/48 constraints.
                              // Otherwise IconButton's internal 32px Material is
                              // expanded to the full hit cell and touches peers.
                              child: _ToolbarAxisCell(
                                key: key == 'toolbar-actions'
                                    ? ValueKey('toolbar-primary-morph-cell-$i')
                                    : null,
                                resolveOpacity:
                                    key == 'toolbar-actions' &&
                                        (_axisMorph ||
                                            _primaryLayoutAnimation.isAnimating)
                                    ? (cell) => _axisCellOpacity(cell, t)
                                    : null,
                                child: Opacity(
                                  opacity: from.containsKey(ids[i])
                                      ? 1
                                      : const Interval(
                                          .5,
                                          1,
                                        ).transform(_primaryProgress),
                                  child: Transform.scale(
                                    // The diagonal grid pitch contracts during an
                                    // axis morph. Match the visual envelope to that
                                    // pitch so adjacent 32px highlights never touch
                                    // or overlap.
                                    scale: math.sqrt((1 - t) * (1 - t) + t * t),
                                    child: Center(
                                      child: scaleButton(
                                        items[i] is InputToolButton ||
                                                items[i] is ToolButton ||
                                                (items[i] is NoteMenuButton &&
                                                    (items[i] as NoteMenuButton)
                                                        .connected)
                                            ? items[i]
                                            : _ToolbarPressFeedback(
                                                child: items[i],
                                              ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                      ],
                    ),
                  ),
                );
                return Listener(
                  onPointerSignal: (event) {
                    if (vertical ||
                        event is! PointerScrollEvent ||
                        event.kind != ui.PointerDeviceKind.mouse ||
                        event.scrollDelta.dx != 0 ||
                        event.scrollDelta.dy == 0 ||
                        !controller.hasClients) {
                      return;
                    }
                    final position = controller.position;
                    final delta = event.scrollDelta.dy;
                    final target = (position.pixels + delta).clamp(
                      position.minScrollExtent,
                      position.maxScrollExtent,
                    );
                    if (target == position.pixels) return;
                    GestureBinding.instance.pointerSignalResolver.register(
                      event,
                      (_) {
                        position.pointerScroll(delta);
                        event.respond(allowPlatformDefault: false);
                      },
                    );
                  },
                  child: pinLast
                      ? Stack(
                          children: [
                            Positioned.fill(
                              left: !vertical && widget.reversed
                                  ? buttonExtent
                                  : 0,
                              top: vertical && widget.reversed
                                  ? buttonExtent
                                  : 0,
                              right: !vertical && !widget.reversed
                                  ? buttonExtent
                                  : 0,
                              bottom: vertical && !widget.reversed
                                  ? buttonExtent
                                  : 0,
                              child: MediaQuery.removePadding(
                                context: context,
                                removeTop: true,
                                removeBottom: true,
                                removeLeft: true,
                                removeRight: true,
                                child: RawScrollbar(
                                  controller: controller,
                                  interactive: false,
                                  thumbVisibility: true,
                                  thickness: 2,
                                  radius: const Radius.circular(1),
                                  child: scrollView,
                                ),
                              ),
                            ),
                            Positioned(
                              left: widget.reversed ? 0 : null,
                              top: widget.reversed ? 0 : null,
                              right: widget.reversed ? null : 0,
                              bottom: widget.reversed ? null : 0,
                              width: buttonExtent,
                              height: buttonExtent,
                              child: Center(
                                child: scaleButton(items[pinnedIndex]),
                              ),
                            ),
                          ],
                        )
                      : scrollView,
                );
              },
            ),
          );
        }

        Offset pointerInArea(Offset global) =>
            (context.findRenderObject()! as RenderBox).globalToLocal(global) -
            margin;
        _updateDrag = (global) =>
            _moveDrag(pointerInArea(global), available, buttonExtent);
        bool prefersScroll(
          Offset origin,
          Offset delta,
          ui.PointerDeviceKind kind,
        ) {
          if (!ScrollConfiguration.of(context).dragDevices.contains(kind) ||
              (vertical
                  ? delta.dy.abs() <= delta.dx.abs()
                  : delta.dx.abs() <= delta.dy.abs())) {
            return false;
          }
          for (final (key, scroll) in [
            (_primaryViewportKey, _primaryScroll),
            (_secondaryViewportKey, _secondaryScroll),
          ]) {
            final box = key.currentContext?.findRenderObject();
            if (scroll.hasClients &&
                scroll.position.hasContentDimensions &&
                scroll.position.maxScrollExtent > 0 &&
                box is RenderBox &&
                box.hasSize &&
                (Offset.zero & box.size).contains(box.globalToLocal(origin))) {
              return true;
            }
          }
          return false;
        }

        bool startGrip(int pointer, Offset origin) {
          final box = _gripGeometryKey.currentContext?.findRenderObject();
          if (_dragging ||
              box is! RenderBox ||
              !box.hasSize ||
              box.size.isEmpty) {
            return false;
          }
          final local = box.globalToLocal(origin);
          _surfaceGrab = null;
          _gripFraction = Offset(
            (local.dx / box.size.width).clamp(0.0, 1.0),
            (local.dy / box.size.height).clamp(0.0, 1.0),
          );
          _interruptDockTravel();
          _dragStartPosition = _position;
          _dragStartDock = _pendingDock ?? _dock;
          _dragPointer = pointer;
          return true;
        }

        Widget holdToDrag(Widget child, {bool grip = false}) =>
            ToolbarDragScope(
              start: grip ? startGrip : _beginSurfaceDrag,
              update: _updateDrag,
              prefersScroll: prefersScroll,
              child: TooltipTheme(
                data: TooltipTheme.of(context)
                    .copyWith(triggerMode: TooltipTriggerMode.manual),
                child: ToolbarHold(
                  key: grip ? const ValueKey('toolbar-drag-handle') : null,
                  child: child,
                ),
              ),
            );
        final handle = Semantics(
          // The Web semantics node must cover the grip itself, not merge its
          // drag hint into the full-screen canvas or its sibling action buttons.
          container: true,
          label: '拖动工具栏',
          hint: '拖动到画布任意位置',
          child: Tooltip(
            message: '拖动工具栏',
            excludeFromSemantics: true,
            child: holdToDrag(
              SizedBox(
                key: _gripGeometryKey,
                width: handleSize.width,
                height: handleSize.height,
                child: Transform.rotate(
                  angle: _orientation.value * math.pi / 2,
                  child: Icon(
                    LucideIcons.gripVertical,
                    size: 16 * _density,
                    color: NoteGlassSurface.foregroundOf(context)
                        .withValues(alpha: .6),
                  ),
                ),
              ),
              grip: true,
            ),
          ),
        );
        ConnectedToolbarGeometry? propertyGeometry() {
          final root = context.findRenderObject();
          final panel = _propertyLayoutKey.currentContext?.findRenderObject();
          final surface = _surfaceKey.currentContext?.findRenderObject();
          if (root is! RenderBox ||
              panel is! RenderBox ||
              surface is! RenderBox ||
              !root.hasSize ||
              !panel.hasSize ||
              !surface.hasSize) {
            return null;
          }
          Rect bounds(RenderBox box) => Rect.fromPoints(
            root.globalToLocal(box.localToGlobal(Offset.zero)),
            root.globalToLocal(
              box.localToGlobal(box.size.bottomRight(Offset.zero)),
            ),
          );
          final actualToolbar = bounds(surface);
          var center = actualToolbar.topLeft + Offset(anchorX, anchorY);
          if (LibraryControls.phone(context) &&
              !_propertySwitchAnimation.isAnimating) {
            final source = widget.propertyAnchorKey?.currentContext
                ?.findRenderObject();
            if (source is RenderBox && source.attached && source.hasSize) {
              center = bounds(source).center;
            }
          }
          return ConnectedToolbarGeometry(
            center,
            bounds(panel),
            actualToolbar,
            root.localToGlobal(Offset.zero),
            devicePixelRatio,
            highlightRadius: toolbarHighlightRadius * _density,
            singleMenuItem: noteMenuHasSingleEntry(panel),
          );
        }

        double connectionOpacity() =>
            _propertiesAnimation.value *
            (_movingPanelKey.currentState?.visualOpacity ?? 1);
        final propertiesInteractive =
            widget.properties != null &&
            !widget.collapsed &&
            _propertiesAnimation.value == 1 &&
            !_propertiesAnimation.isAnimating &&
            !_propertySwitchAnimation.isAnimating &&
            !_primaryActionsMoving &&
            !_secondaryAnimation.isAnimating &&
            _pendingDock == null &&
            _pendingOrientation == null &&
            !_rowRelocating;
        void dismissOutside(PointerDownEvent event) {
          if (ModalRoute.isCurrentOf(context) != false) {
            widget.onDismissProperties?.call();
          }
        }

        final surface = Stack(
          children: [
            if (propertiesVisible && connectedProperties)
              Positioned.fill(
                child: ConnectedToolbarGlass(
                  geometry: propertyGeometry,
                  toolbarPath: (bounds) =>
                      surfaceClipper.getClip(bounds.size).shift(bounds.topLeft),
                  horizontal: sideProperties,
                  opacity: connectionOpacity,
                  changes: _propertyGeometryChanges,
                  color: glass,
                  backdropKey: _glassBackdropKey,
                ),
              ),
            if (propertiesVisible)
              Positioned.fill(
                key: const ValueKey('toolbar-properties-position'),
                child: _MovingToolbarPanel(
                  key: _movingPanelKey,
                  hidden: _propertiesAnimation.value == 0,
                  motion: _propertyPlacementAnimation,
                  layout: _ToolbarPanelLayout(
                    toolbar: toolbarRect,
                    anchor: toolbarRect.topLeft + Offset(anchorX, anchorY),
                    margin: panelInsets,
                    maxPanelWidth: propertyWidth,
                    maxPanelHeight: propertyMaxHeight,
                    side: sideProperties,
                    below: placeBelow,
                    right: _dock == 'right',
                  ),
                  child: FadeTransition(
                    opacity: _propertiesAnimation,
                    child: ScaleTransition(
                      scale: Tween<double>(
                        begin: .96,
                        end: 1,
                      ).animate(_propertiesAnimation),
                      alignment: propertyAlignment,
                      child: TapRegion(
                        groupId: this,
                        onTapOutside: widget.editingText
                            ? null
                            : dismissOutside,
                        child:
                            NotificationListener<SizeChangedLayoutNotification>(
                              onNotification: (_) {
                                _propertyGeometryChanges.value++;
                                return true;
                              },
                              child: SizeChangedLayoutNotifier(
                                child: SizedBox(
                                  key: _propertyLayoutKey,
                                  child: FocusScope(
                                    node: _propertyFocusScope,
                                    child: NoteGlassSurface(
                                      key: const ValueKey(
                                        'toolbar-property-bar',
                                      ),
                                      radius: 26,
                                      paintBackground: !connectedProperties,
                                      borderColor: connectedProperties
                                          ? Colors.transparent
                                          : null,
                                      child: _PropertyResize(
                                        child: AnimatedSwitcher(
                                          duration: const Duration(
                                            milliseconds: 160,
                                          ),
                                          reverseDuration: const Duration(
                                            milliseconds: 120,
                                          ),
                                          layoutBuilder: (current, previous) =>
                                              Stack(
                                                alignment: Alignment.topLeft,
                                                children: [
                                                  for (final old in previous)
                                                    Positioned.fill(
                                                      child: IgnorePointer(
                                                        child: ExcludeFocus(
                                                          child:
                                                              ExcludeSemantics(
                                                                child: old,
                                                              ),
                                                        ),
                                                      ),
                                                    ),
                                                  ?current,
                                                ],
                                              ),
                                          child: IgnorePointer(
                                            key: ValueKey(
                                              _retainedProperties?.key,
                                            ),
                                            ignoring: !propertiesInteractive,
                                            child: ExcludeFocus(
                                              excluding: !propertiesInteractive,
                                              child: ExcludeSemantics(
                                                excluding:
                                                    !propertiesInteractive,
                                                child:
                                                    _retainedProperties ??
                                                    const SizedBox.shrink(),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                      ),
                    ),
                  ),
                ),
              ),
            // Drag, rotation and row layout already interpolate these bounds.
            // Do not restart an implicit tween on their last frame.
            Positioned(
              key: const ValueKey('floating-toolbar'),
              left: origin.dx + margin.dx,
              top: origin.dy + margin.dy,
              width: size.width,
              height: size.height,
              child: ClipPath(
                clipper: surfaceClipper,
                child: BackdropFilter(
                  enabled: !(propertiesVisible && connectedProperties),
                  backdropGroupKey: _glassBackdropKey,
                  filter: NoteGlassSurface.filterFor(
                    1,
                    brightness: Theme.of(context).brightness,
                  ),
                  child: CustomPaint(
                    foregroundPainter: _ToolbarOutline(
                      color: border,
                      radius: radius,
                      highlightRadius: toolbarHighlightRadius * _density,
                      axisClipper: surfaceClipper.diagonal
                          ? surfaceClipper
                          : null,
                      gapX:
                          connectedProperties &&
                              propertiesVisible &&
                              _propertiesAnimation.value > 0 &&
                              !sideProperties
                          ? anchorX
                          : null,
                      gapAtBottom: placeBelow,
                      gapY:
                          connectedProperties &&
                              propertiesVisible &&
                              _propertiesAnimation.value > 0 &&
                              sideProperties
                          ? anchorY
                          : null,
                      gapAtRight: _dock != 'right',
                      propertyCenter: Offset(anchorX, anchorY),
                      connectionOpacity: connectionOpacity,
                      singleMenuConnection: () {
                        final geometry = propertyGeometry();
                        return sideProperties &&
                                geometry?.singleMenuItem == true
                            ? geometry!
                                  .connectionPath(true)
                                  .shift(-geometry.toolbar.topLeft)
                            : null;
                      },
                    ),
                    child: IconButtonTheme(
                      data: IconButtonThemeData(
                        style: ButtonStyle(
                          foregroundColor: WidgetStateProperty.resolveWith(
                            (states) => states.contains(WidgetState.disabled)
                                ? NoteGlassSurface.foregroundOf(context)
                                      .withValues(alpha: .5)
                                : NoteGlassSurface.foregroundOf(context),
                          ),
                          overlayColor: WidgetStatePropertyAll(
                            NoteGlassSurface.foregroundOf(context)
                                .withValues(alpha: .10),
                          ),
                          backgroundColor: const WidgetStatePropertyAll(
                            Colors.transparent,
                          ),
                          minimumSize: const WidgetStatePropertyAll(
                            Size.square(toolbarHighlightDiameter),
                          ),
                          maximumSize: const WidgetStatePropertyAll(
                            Size.square(toolbarHighlightDiameter),
                          ),
                          tapTargetSize: MaterialTapTargetSize.padded,
                          padding: const WidgetStatePropertyAll(
                            EdgeInsets.zero,
                          ),
                          shape: const WidgetStatePropertyAll(CircleBorder()),
                          iconSize: const WidgetStatePropertyAll(20),
                        ),
                      ),
                      child: TapRegion(
                        groupId: this,
                        child: FloatingToolbarSurface(
                          key: _surfaceKey,
                          child: Material(
                            color: propertiesVisible && connectedProperties
                                ? Colors.transparent
                                : glass,
                            surfaceTintColor: Colors.transparent,
                            elevation: 0,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(radius),
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                if (_collapseAnimation.value < 1)
                                  Opacity(
                                    key: const ValueKey(
                                      'toolbar-collapse-expanded-opacity',
                                    ),
                                    opacity: expandedOpacity,
                                    child: IgnorePointer(
                                      ignoring: !expandedInteractive,
                                      child: ExcludeFocus(
                                        excluding: !expandedInteractive,
                                        child: ExcludeSemantics(
                                          excluding: !expandedInteractive,
                                          child: holdToDrag(
                                            OverflowBox(
                                              alignment: Alignment.center,
                                              minWidth: expandedSize.width,
                                              maxWidth: expandedSize.width,
                                              minHeight: expandedSize.height,
                                              maxHeight: expandedSize.height,
                                              child: Column(
                                                children: [
                                                  if (widget.header != null)
                                                    SizedBox(
                                                      height: math.min(
                                                        _headerHeight,
                                                        expandedSize.height,
                                                      ),
                                                      child: ExcludeFocus(
                                                        excluding:
                                                            _primaryActionsMoving,
                                                        child: ExcludeSemantics(
                                                          excluding:
                                                              _primaryActionsMoving,
                                                          child: IgnorePointer(
                                                            ignoring:
                                                                _primaryActionsMoving,
                                                            child:
                                                                widget.header,
                                                          ),
                                                        ),
                                                      ),
                                                    ),
                                                  Expanded(
                                                    child: Padding(
                                                      padding: EdgeInsets.all(
                                                        rowInset,
                                                      ),
                                                      // A single live handle and button set preserve pointer capture,
                                                      // focus and tool state while the row smoothly becomes a column.
                                                      child: Stack(
                                                        children: [
                                                          if (secondary
                                                              .isNotEmpty)
                                                            Positioned(
                                                              key:
                                                                  const ValueKey(
                                                                    'toolbar-row-divider',
                                                                  ),
                                                              left: vertical
                                                                  ? (rowExtent -
                                                                            rowInset) *
                                                                        extraRow
                                                                  : 8 * _density,
                                                              top: vertical
                                                                  ? 8 * _density
                                                                  : (rowExtent -
                                                                            rowInset) *
                                                                        extraRow,
                                                              width: vertical
                                                                  ? 1
                                                                  : math.max(
                                                                      0,
                                                                      expandedSize
                                                                              .width -
                                                                          28 *
                                                                              _density,
                                                                    ),
                                                              height: vertical
                                                                  ? math.max(
                                                                      0,
                                                                      expandedSize
                                                                              .height -
                                                                          _headerHeight -
                                                                          28 *
                                                                              _density,
                                                                    )
                                                                  : 1,
                                                              child: ColoredBox(
                                                                color:
                                                                    NoteGlassSurface.foregroundOf(
                                                                      context,
                                                                    ).withValues(
                                                                      alpha:
                                                                          .12 *
                                                                          extraRow,
                                                                    ),
                                                              ),
                                                            ),
                                                          Positioned(
                                                            key: const ValueKey(
                                                              'toolbar-handle-position',
                                                            ),
                                                            left: mainX,
                                                            top: mainY,
                                                            child: handle,
                                                          ),
                                                          Positioned(
                                                            key: const ValueKey(
                                                              'toolbar-primary-position',
                                                            ),
                                                            left:
                                                                mainX +
                                                                buttonExtent *
                                                                    (1 - t),
                                                            top:
                                                                mainY +
                                                                buttonExtent *
                                                                    t,
                                                            width: math.max(
                                                              0,
                                                              expandedSize
                                                                      .width -
                                                                  _rowPadding -
                                                                  extraRow *
                                                                      rowExtent *
                                                                      t -
                                                                  buttonExtent *
                                                                      (1 - t),
                                                            ),
                                                            height: math.max(
                                                              0,
                                                              expandedSize
                                                                      .height -
                                                                  _headerHeight -
                                                                  _rowPadding -
                                                                  extraRow *
                                                                      rowExtent *
                                                                      (1 - t) -
                                                                  buttonExtent *
                                                                      t,
                                                            ),
                                                            // Intermediate orientations interpolate square button bounds.
                                                            // Do not permit pointer, keyboard or accessibility activation
                                                            // until the orientation has settled; the grip remains live.
                                                            child: ExcludeFocus(
                                                              excluding:
                                                                  _primaryActionsMoving,
                                                              child: ExcludeSemantics(
                                                                excluding:
                                                                    _primaryActionsMoving,
                                                                child: IgnorePointer(
                                                                  ignoring:
                                                                      _primaryActionsMoving,
                                                                  child:
                                                                      actionRow(
                                                                        buttons,
                                                                        'toolbar-actions',
                                                                      ),
                                                                ),
                                                              ),
                                                            ),
                                                          ),
                                                          if (secondary
                                                              .isNotEmpty)
                                                            Positioned(
                                                              key:
                                                                  const ValueKey(
                                                                    'toolbar-secondary-position',
                                                                  ),
                                                              left: secondX,
                                                              top: secondY,
                                                              width: math.max(
                                                                0,
                                                                expandedSize
                                                                        .width -
                                                                    _rowPadding -
                                                                    rowExtent *
                                                                        t,
                                                              ),
                                                              height: math.max(
                                                                0,
                                                                expandedSize
                                                                        .height -
                                                                    _headerHeight -
                                                                    _rowPadding -
                                                                    rowExtent *
                                                                        (1 - t),
                                                              ),
                                                              child: IgnorePointer(
                                                                ignoring:
                                                                    _rowRelocating ||
                                                                    _primaryActionsMoving ||
                                                                    _secondaryAnimation
                                                                        .isAnimating ||
                                                                    widget
                                                                        .secondaryChildren
                                                                        .isEmpty,
                                                                child: ExcludeFocus(
                                                                  excluding:
                                                                      widget
                                                                          .secondaryChildren
                                                                          .isEmpty ||
                                                                      _secondaryAnimation
                                                                          .isAnimating ||
                                                                      _primaryActionsMoving ||
                                                                      _rowRelocating,
                                                                  child: ExcludeSemantics(
                                                                    excluding:
                                                                        widget
                                                                            .secondaryChildren
                                                                            .isEmpty ||
                                                                        _secondaryAnimation
                                                                            .isAnimating ||
                                                                        _primaryActionsMoving ||
                                                                        _rowRelocating,
                                                                    child: FadeTransition(
                                                                      opacity:
                                                                          _secondaryAnimation,
                                                                      child: actionRow(
                                                                        secondary,
                                                                        'toolbar-secondary-actions',
                                                                      ),
                                                                    ),
                                                                  ),
                                                                ),
                                                              ),
                                                            ),
                                                        ],
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                if (_collapseAnimation.value > 0)
                                  Opacity(
                                    key: const ValueKey(
                                      'toolbar-collapse-bubble-opacity',
                                    ),
                                    opacity: bubbleOpacity,
                                    child: IgnorePointer(
                                      ignoring: !bubbleInteractive,
                                      child: ExcludeFocus(
                                        excluding: !bubbleInteractive,
                                        child: ExcludeSemantics(
                                          excluding: !bubbleInteractive,
                                          child: Center(
                                            child: SizedBox.fromSize(
                                              size: ballSize,
                                              child: Listener(
                                                onPointerCancel: (_) =>
                                                    _cancelBubbleDrag(),
                                                child: GestureDetector(
                                                  key: const ValueKey(
                                                    'collapsed-toolbar-ball',
                                                  ),
                                                  onPanStart: (_) {
                                                    _bubbleDragStart =
                                                        _bubblePosition;
                                                    _trackGeometry();
                                                  },
                                                  onPanUpdate: (event) => setState(() {
                                                    _trackDragGeometry();
                                                    _bubblePosition = Offset(
                                                      travel.dx == 0
                                                          ? 1
                                                          : (_bubblePosition
                                                                        .dx +
                                                                    event
                                                                            .delta
                                                                            .dx /
                                                                        travel
                                                                            .dx)
                                                                .clamp(0, 1),
                                                      travel.dy == 0
                                                          ? 1
                                                          : (_bubblePosition
                                                                        .dy +
                                                                    event
                                                                            .delta
                                                                            .dy /
                                                                        travel
                                                                            .dy)
                                                                .clamp(0, 1),
                                                    );
                                                  }),
                                                  onPanCancel:
                                                      _cancelBubbleDrag,
                                                  onPanEnd: (_) {
                                                    _bubbleDragStart = null;
                                                    _trackGeometry();
                                                  },
                                                  child: IconButton(
                                                    tooltip: '展开工具栏',
                                                    onPressed: widget.onExpand,
                                                    icon: const Icon(
                                                      LucideIcons.penLine,
                                                      color: Color(0xff3b82f6),
                                                      size: 20,
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            if (propertiesVisible && connectedProperties)
              Positioned.fill(
                child: ConnectedToolbarOutline(
                  geometry: propertyGeometry,
                  opacity: connectionOpacity,
                  horizontal: sideProperties,
                  changes: _propertyGeometryChanges,
                ),
              ),
          ],
        );
        return TextFieldTapRegion(
          enabled: widget.editingText,
          onTapOutside: dismissOutside,
          child: surface,
        );
      },
    ),
  );
}
