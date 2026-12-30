import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'note_menu.dart' show NoteGlassSurface;
import 'selection_toolbar_layout.dart';
import 'selection_toolbar_motion.dart';
import 'toolbar_connected_glass.dart';
import 'toolbar_metrics.dart';
import 'toolbar_popover.dart';

/// The selection toolbar's commands share a non-modal glass layer with the
/// source. Layout reads the real moving toolbar before laying out its panel.
class SelectionCommandLayer extends StatefulWidget {
  const SelectionCommandLayer({
    super.key,
    required this.delegate,
    required this.sources,
    this.wideSources = const {},
    this.textSource,
    required this.selectionRevision,
    required this.bar,
  });

  final SelectionToolbarLayout delegate;
  final List<GlobalKey> sources;
  final Set<GlobalKey> wideSources;
  final GlobalKey? textSource;
  final int selectionRevision;
  final Widget Function(bool sharedGlass) bar;

  @override
  State<SelectionCommandLayer> createState() => SelectionCommandLayerState();
}

class SelectionCommandLayerState extends State<SelectionCommandLayer>
    with TickerProviderStateMixin {
  final _root = GlobalKey();
  final _region = Object();
  final _geometry = ValueNotifier<ConnectedToolbarGeometry?>(null);
  Rect? _toolbar;
  Offset? _sourceOffset;
  Offset _rootOrigin = Offset.zero;
  ToolbarPopoverSession? _active, _retained;
  ConnectedToolbarGeometry? _switchFrom;
  final _fading = <ToolbarPopoverSession, double>{};
  final _panelConstraints = <ToolbarPopoverSession, BoxConstraints>{};
  GlobalKey? get activeAnchor => _active?.anchor;
  ToolbarPopoverSession? get liveEdit =>
      _active?.editing == true ? _active : null;
  GlobalKey? get highlightedAnchor => _switchFrom == null ? activeAnchor : null;
  late final _switch =
      AnimationController(
        animationBehavior: AnimationBehavior.preserve,
        vsync: this,
        duration: const Duration(milliseconds: 220),
      )..addStatusListener((status) {
        if (status == AnimationStatus.completed && _switchFrom != null) {
          setState(_clearSwitch);
        }
      });
  double get _progress =>
      _switchFrom == null ? 1 : Curves.easeInOutCubic.transform(_switch.value);
  static double _fadeOut(double t) =>
      1 - const Interval(0, .8, curve: Curves.easeOutQuad).transform(t);
  static double _fadeIn(double t) =>
      const Interval(.2, 1, curve: Curves.easeInQuad).transform(t);
  late final _motion =
      AnimationController(
        animationBehavior: AnimationBehavior.preserve,
        vsync: this,
        duration: const Duration(milliseconds: 160),
        reverseDuration: const Duration(milliseconds: 240),
      )..addStatusListener((status) {
        if (status == AnimationStatus.dismissed && _active == null) {
          setState(() {
            _retained = null;
            _clearSwitch();
          });
        }
      });

  void _clearSwitch() {
    _switch.stop();
    _switchFrom = null;
    _fading.clear();
    _panelConstraints.removeWhere((session, _) => session != _retained);
  }

  bool dismiss() {
    if (_active == null) return false;
    _active!.close();
    return true;
  }

  @override
  void didUpdateWidget(SelectionCommandLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectionRevision != widget.selectionRevision) dismiss();
  }

  GlobalKey? _resolve(Rect anchor) {
    for (final key in widget.sources) {
      final box = key.currentContext?.findRenderObject();
      if (box is RenderBox &&
          box.attached &&
          box.hasSize &&
          (box.localToGlobal(box.size.center(Offset.zero)) - anchor.center)
                  .distance <
              1) {
        return key;
      }
    }
    return null;
  }

  Future<Object?> _open(GlobalKey source, WidgetBuilder build) {
    if (_active?.anchor == source) {
      final session = _active!;
      session.close();
      return session.result;
    }
    final bar = _toolbar;
    final root = _root.currentContext?.findRenderObject();
    final box = source.currentContext?.findRenderObject();
    if (bar == null ||
        root is! RenderBox ||
        box is! RenderBox ||
        !box.hasSize) {
      return Future.value();
    }
    _rootOrigin = root.localToGlobal(Offset.zero);
    _sourceOffset =
        box.localToGlobal(box.size.center(Offset.zero), ancestor: root) -
        bar.topLeft;
    final old = _active;
    final frame = _geometry.value;
    final previous = _retained;
    final previousProgress = _progress;
    final canSwitch = previous != null && frame != null && _motion.value > 0;
    late final ToolbarPopoverSession session;
    session = ToolbarPopoverSession(
      anchor: source,
      builder: build,
      onClose: () {
        if (!mounted || !identical(_active, session)) return;
        _switch.stop();
        setState(() {
          _active = null;
        });

        _motion.animateBack(0, curve: Curves.easeInOutCubic);
      },
    );
    setState(() {
      _active = _retained = session;
      if (canSwitch) {
        _switchFrom = frame;
        _fading.updateAll((_, weight) => weight * _fadeOut(previousProgress));
        _fading[previous] = _fadeIn(previousProgress);
        _fading.removeWhere((_, weight) => weight < .01);
        if (_fading.length > 2) {
          final layers = _fading.entries.toList()
            ..sort((a, b) => b.value.compareTo(a.value));
          for (final entry in layers.skip(2)) {
            _fading.remove(entry.key);
          }
        }
        _panelConstraints.removeWhere((id, _) => !_fading.containsKey(id));
      } else {
        _clearSwitch();
      }
    });
    old?.close();

    _motion.animateTo(1, curve: Curves.easeOutCubic);
    if (canSwitch) _switch.forward(from: 0);

    return session.result;
  }

  Path _toolbarPath(Rect rect) =>
      Path()
        ..addRRect(RRect.fromRectAndRadius(rect, const Radius.circular(24)));

  @override
  Widget build(BuildContext context) => ToolbarPopoverHost(
    resolveAnchor: _resolve,
    open: _open,
    activeAnchor: _active?.anchor,
    paintSourceHighlight: _switchFrom == null,
    drawsSourceFeedback: true,
    dismiss: dismiss,
    child: AnimatedBuilder(
      animation: Listenable.merge([_motion, _switch]),
      child: widget.bar(_retained != null),
      builder: (context, bar) {
        final session = _retained;
        final surface = NoteGlassSurface.backgroundOf(context);
        final alpha = _motion.value;
        ConnectedToolbarGeometry? geometry() => _geometry.value;
        final media = MediaQuery.of(context);
        final insets = EdgeInsets.fromLTRB(
          math.max(media.padding.left, media.viewInsets.left) + 12,
          math.max(media.padding.top, media.viewInsets.top) + 12,
          math.max(media.padding.right, media.viewInsets.right) + 12,
          math.max(media.padding.bottom, media.viewInsets.bottom) + 12,
        );
        final progress = _progress;
        final interactive =
            _active != null && !_motion.isAnimating && _switchFrom == null;
        final editingText =
            widget.textSource != null && activeAnchor == widget.textSource;
        final layout = ClipRect(
          child: CustomMultiChildLayout(
            key: _root,
            delegate: _SelectionCommandLayout(
              rootOrigin: _rootOrigin,
              sourceOffset: _sourceOffset,
              toolbar: () => _toolbar,
              obstacle: () => widget.delegate.obstacle,
              insets: insets,
              pixelRatio: media.devicePixelRatio,
              maxPanelWidth: widget.wideSources.contains(session?.anchor)
                  ? 680
                  : 340,
              geometry: _geometry,
              incoming: session,
              outgoing: _fading.keys.toList(),
              panelConstraints: _panelConstraints,
              morphFrom: _switchFrom,
              progress: progress,
            ),
            children: [
              if (session != null)
                LayoutId(
                  id: _Slot.glass,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      ConnectedToolbarGlass(
                        geometry: geometry,
                        toolbarPath: _toolbarPath,
                        horizontal: false,
                        opacity: () => alpha,
                        changes: _geometry,
                        color: surface,
                      ),
                      if (_switchFrom != null)
                        IgnorePointer(
                          child: CustomPaint(
                            painter: _MovingPinHighlight(_geometry, alpha),
                          ),
                        ),
                    ],
                  ),
                ),
              LayoutId(
                key: const ValueKey(_Slot.toolbar),
                id: _Slot.toolbar,
                child: SelectionToolbarMotion(
                  delegate: widget.delegate,
                  onLayout: (bounds) => _toolbar = bounds,
                  child: TapRegion(
                    groupId: _region,
                    onTapOutside: _active == null || editingText
                        ? null
                        : (_) => dismiss(),
                    child: NotificationListener<ScrollStartNotification>(
                      onNotification: (event) {
                        if (event.depth == 0 &&
                            event.metrics.axis == Axis.horizontal &&
                            _active != null) {
                          WidgetsBinding.instance.addPostFrameCallback((_) {
                            if (mounted) dismiss();
                          });
                        }
                        return false;
                      },
                      child: bar!,
                    ),
                  ),
                ),
              ),
              if (session != null) ...[
                for (final entry in _fading.entries)
                  _panel(
                    entry.key,
                    alpha * _fadeOut(progress) * entry.value,
                    false,
                  ),
                _panel(session, alpha * _fadeIn(progress), interactive),
                LayoutId(
                  id: _Slot.outline,
                  child: ConnectedToolbarOutline(
                    geometry: geometry,
                    opacity: () => alpha,
                    horizontal: false,
                    changes: _geometry,
                    toolbarBorder: NoteGlassSurface.borderOf(context),
                  ),
                ),
              ],
            ],
          ),
        );
        return TextFieldTapRegion(
          enabled: editingText,
          onTapOutside: (_) => dismiss(),
          child: layout,
        );
      },
    ),
  );

  Widget _panel(
    ToolbarPopoverSession session,
    double opacity,
    bool interactive,
  ) => LayoutId(
    key: ObjectKey(session),
    id: session,
    child: ClipRRect(
      clipper: _SelectionPanelClipper(_geometry),
      child: TapRegion(
        groupId: _region,
        child: IgnorePointer(
          ignoring: !interactive,
          child: ExcludeFocus(
            excluding: !interactive,
            child: ExcludeSemantics(
              excluding: !interactive,
              child: Opacity(
                opacity: opacity,
                child: NoteGlassSurface(
                  radius: 26,
                  paintBackground: false,
                  borderColor: Colors.transparent,
                  child: session.content(),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  @override
  void dispose() {
    final session = _active;
    _active = null;
    session?.close();
    _switch.dispose();
    _motion.dispose();
    _geometry.dispose();
    super.dispose();
  }
}

enum _Slot { glass, toolbar, outline }

class _MovingPinHighlight extends CustomPainter {
  _MovingPinHighlight(this.geometry, this.opacity) : super(repaint: geometry);
  final ValueNotifier<ConnectedToolbarGeometry?> geometry;
  final double opacity;

  @override
  void paint(Canvas canvas, Size size) {
    final frame = geometry.value;
    if (frame == null || !frame.hasPanel) return;
    canvas.drawCircle(
      frame.anchor,
      toolbarHighlightRadius,
      Paint()
        ..color = const Color(0x52ffffff)
            .withValues(alpha: (82 / 255) * opacity),
    );
  }

  @override
  bool shouldRepaint(_MovingPinHighlight oldDelegate) =>
      oldDelegate.opacity != opacity;
}

class _SelectionPanelClipper extends CustomClipper<RRect> {
  _SelectionPanelClipper(this.geometry) : super(reclip: geometry);
  final ValueNotifier<ConnectedToolbarGeometry?> geometry;

  @override
  RRect getClip(Size size) {
    final frame = geometry.value;
    return RRect.fromRectAndRadius(
      frame?.hasPanel == true ? Offset.zero & frame!.panel.size : Rect.zero,
      const Radius.circular(26),
    );
  }

  @override
  bool shouldReclip(_SelectionPanelClipper oldClipper) =>
      oldClipper.geometry != geometry;
}

class _SelectionCommandLayout extends MultiChildLayoutDelegate {
  _SelectionCommandLayout({
    required this.rootOrigin,
    required this.sourceOffset,
    required this.toolbar,
    required this.obstacle,
    required this.insets,
    required this.pixelRatio,
    required this.maxPanelWidth,
    required this.geometry,
    required this.incoming,
    required this.outgoing,
    required this.panelConstraints,
    required this.morphFrom,
    required this.progress,
  });

  final Offset rootOrigin;
  final Offset? sourceOffset;
  final Rect? Function() toolbar, obstacle;
  final EdgeInsets insets;
  final double pixelRatio;
  final double maxPanelWidth;
  final ValueNotifier<ConnectedToolbarGeometry?> geometry;
  final ToolbarPopoverSession? incoming;
  final List<ToolbarPopoverSession> outgoing;
  final Map<ToolbarPopoverSession, BoxConstraints> panelConstraints;
  final ConnectedToolbarGeometry? morphFrom;
  final double progress;

  static const _gap = 28.0;

  @override
  void performLayout(Size size) {
    layoutChild(_Slot.toolbar, BoxConstraints.loose(size));
    positionChild(_Slot.toolbar, Offset.zero);
    final session = incoming;
    if (session == null) return;
    final bar = toolbar();
    final offset = sourceOffset;
    final point = bar == null || offset == null ? null : bar.topLeft + offset;
    if (bar == null || point == null || !bar.contains(point)) {
      for (final id in [session, ...outgoing]) {
        layoutChild(id, BoxConstraints.loose(size));
        positionChild(id, size.bottomRight(Offset.zero));
      }
      geometry.value = bar == null
          ? null
          : ConnectedToolbarGeometry(
              Offset.zero,
              Rect.zero,
              bar,
              rootOrigin,
              pixelRatio,
              hasPanel: false,
            );
    } else {
      final collision = obstacle();
      final top = bar.top - _gap, bottom = bar.bottom + _gap;
      ({double left, double right, double width, double height}) lane(
        bool below,
        Offset pin,
      ) {
        var left = insets.left, right = size.width - insets.right;
        var edge = below ? size.height - insets.bottom : insets.top;
        if (collision != null &&
            (below
                ? collision.bottom > bar.bottom && collision.top < edge
                : collision.top < bar.top && collision.bottom > edge)) {
          final blocks = collision.inflate(8);
          if (collision.height > collision.width &&
              pin.dx + toolbarHighlightRadius <= blocks.left) {
            right = math.min(right, blocks.left);
          } else if (collision.height > collision.width &&
              pin.dx - toolbarHighlightRadius >= blocks.right) {
            left = math.max(left, blocks.right);
          } else if (blocks.right > left && blocks.left < right) {
            edge = below
                ? math.min(edge, blocks.top)
                : math.max(edge, blocks.bottom);
          }
        }
        return (
          left: left,
          right: right,
          width: math.max(0.0, right - left),
          height: math.max(0.0, below ? edge - bottom : top - edge),
        );
      }

      final above = lane(false, point), below = lane(true, point);
      final placeBelow =
          math.min(maxPanelWidth, below.width) * below.height >=
          math.min(maxPanelWidth, above.width) * above.height;
      final room = placeBelow ? below : above;
      final constraints = panelConstraints[session] = BoxConstraints(
        maxWidth: math.min(maxPanelWidth, room.width),
        maxHeight: room.height,
      );
      final panel = layoutChild(session, constraints);

      Rect fit(Rect value, bool below, Offset pin) {
        final space = lane(below, pin);
        final width = math.min(value.width, space.width);
        final height = math.min(value.height, space.height);
        // Keep the neck inside the face of the clipped panel as it slides.
        final neckInset = math.min(toolbarHighlightRadius, width / 2);
        final left = math.max(space.left, pin.dx + neckInset - width);
        final right = math.min(space.right - width, pin.dx - neckInset);
        final x = left <= right
            ? value.left.clamp(left, right)
            : value.left.clamp(
                space.left,
                math.max(space.left, space.right - width),
              );
        return Rect.fromLTWH(
          x.toDouble(),
          below ? bottom : top - height,
          width,
          height,
        );
      }

      final target = fit(
        Rect.fromCenter(
          center: point,
          width: panel.width,
          height: panel.height,
        ),
        placeBelow,
        point,
      );
      var live = target;
      var pin = point;
      if (morphFrom case final previous? when progress < 1) {
        final delta = bar.topLeft - previous.toolbar.topLeft;
        final oldPin = previous.anchor + delta;
        final oldBelow = previous.panel.center.dy > previous.toolbar.center.dy;
        final old = fit(previous.panel.shift(delta), oldBelow, oldPin);
        final occupied = collision?.inflate(8);
        final crosses =
            occupied != null &&
            !old.overlaps(occupied) &&
            !target.overlaps(occupied) &&
            old.expandToInclude(target).overlaps(occupied);
        if (oldBelow != placeBelow || crosses) {
          // A route to the other lane may cross an opaque toolbar. Retract
          // towards the edge, carry the pin across, then open on the safe side.
          final leaving = progress < .5;
          final side = leaving ? oldBelow : placeBelow;
          final end = leaving ? old : target;
          final fraction = leaving
              ? (1 - progress * 2).clamp(0.0, 1.0)
              : ((progress - .5) * 2).clamp(0.0, 1.0);
          pin = leaving ? oldPin : point;
          live = fit(
            Rect.fromLTWH(end.left, end.top, end.width, end.height * fraction),
            side,
            pin,
          );
        } else {
          pin = Offset.lerp(oldPin, point, progress)!;
          live = fit(Rect.lerp(old, target, progress)!, placeBelow, pin);
        }
      }
      final hasRoom = live.width > 0 && live.height > 1;
      final origin = hasRoom ? live.topLeft : size.bottomRight(Offset.zero);
      for (final id in outgoing) {
        layoutChild(
          id,
          (panelConstraints[id] ?? BoxConstraints.loose(size)).enforce(
            BoxConstraints.loose(size),
          ),
        );
        positionChild(id, origin);
      }
      positionChild(session, origin);
      geometry.value = ConnectedToolbarGeometry(
        pin,
        live,
        bar,
        rootOrigin,
        pixelRatio,
        hasPanel: hasRoom,
      );
    }
    for (final layer in [_Slot.glass, _Slot.outline]) {
      layoutChild(layer, BoxConstraints.tight(size));
      positionChild(layer, Offset.zero);
    }
  }

  @override
  bool shouldRelayout(_SelectionCommandLayout oldDelegate) => true;
}
