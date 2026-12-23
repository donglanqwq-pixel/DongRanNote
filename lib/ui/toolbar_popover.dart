import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'menu_motion.dart';
import 'note_menu.dart' show NoteGlassSurface, noteMenuHasSingleEntry;
import 'toolbar_metrics.dart';

/// Marks content whose surrounding glass and positioning belong to the route.
class InheritedToolbarPopover extends InheritedWidget {
  const InheritedToolbarPopover({super.key, required super.child});

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<InheritedToolbarPopover>() !=
      null;

  @override
  bool updateShouldNotify(InheritedToolbarPopover oldWidget) => false;
}

/// Editor-local routing; only registered live toolbar sources are accepted.
class ToolbarPopoverHost extends InheritedWidget {
  const ToolbarPopoverHost({
    super.key,
    required this.resolveAnchor,
    required this.open,
    required this.activeAnchor,
    this.paintSourceHighlight = true,
    this.drawsSourceFeedback = false,
    required this.dismiss,
    required super.child,
  });
  final GlobalKey? Function(Rect) resolveAnchor;
  final Future<Object?> Function(GlobalKey, WidgetBuilder) open;
  final GlobalKey? activeAnchor;
  final bool paintSourceHighlight;
  final bool drawsSourceFeedback;
  final VoidCallback dismiss;
  static ToolbarPopoverHost? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ToolbarPopoverHost>();
  @override
  bool updateShouldNotify(ToolbarPopoverHost oldWidget) =>
      activeAnchor != oldWidget.activeAnchor ||
      paintSourceHighlight != oldWidget.paintSourceHighlight ||
      drawsSourceFeedback != oldWidget.drawsSourceFeedback;
}

/// A result becomes observable only once its actual content has unmounted.
class ToolbarPopoverSession {
  ToolbarPopoverSession({
    required this.anchor,
    required this.builder,
    required this.onClose,
  });
  final GlobalKey anchor;
  final WidgetBuilder builder;
  final VoidCallback onClose;
  final _result = Completer<Object?>();
  final _closeListeners = <VoidCallback>{};
  final _backGuards = <bool Function()>{};
  Future<Object?> get result => _result.future;
  Object? _value;
  bool _closing = false, _mounted = false;

  /// Closing content remains mounted for its exit frames, but is no longer a
  /// valid source for deferred native operations.
  bool get isOpen => !_closing;

  VoidCallback registerBackGuard(bool Function() guard) {
    _backGuards.add(guard);
    return () => _backGuards.remove(guard);
  }

  void dismiss() {
    if (_backGuards.every((guard) => guard())) close();
  }

  /// Commit a live edit before a newly pressed control can mutate the canvas.
  VoidCallback listenToClose(VoidCallback listener) {
    if (!_closing) _closeListeners.add(listener);
    return () => _closeListeners.remove(listener);
  }

  void close([Object? value]) {
    if (_closing) return;
    _closing = true;
    _value = value;
    for (final listener in List<VoidCallback>.of(_closeListeners)) {
      listener();
    }
    _closeListeners.clear();
    onClose();
    if (!_mounted) _complete();
  }

  void _complete() {
    if (!_result.isCompleted) _result.complete(_value);
  }

  Widget content() =>
      _ToolbarPopoverContent(key: ObjectKey(this), session: this);
}

class ToolbarPopoverScope extends InheritedWidget {
  const ToolbarPopoverScope({
    super.key,
    required this.session,
    required super.child,
  });
  final ToolbarPopoverSession session;
  @override
  bool updateShouldNotify(ToolbarPopoverScope oldWidget) =>
      session != oldWidget.session;
}

/// One back guard for both a normal route and editor-hosted panel content.
/// PopScope alone only guards the underlying route, not a hosted session.
class ToolbarPopoverBackScope extends StatefulWidget {
  const ToolbarPopoverBackScope({
    super.key,
    required this.canPop,
    required this.child,
  });
  final bool canPop;
  final Widget child;
  @override
  State<ToolbarPopoverBackScope> createState() =>
      _ToolbarPopoverBackScopeState();
}

class _ToolbarPopoverBackScopeState extends State<ToolbarPopoverBackScope> {
  ToolbarPopoverSession? _session;
  VoidCallback? _removeGuard;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final session = context
        .dependOnInheritedWidgetOfExactType<ToolbarPopoverScope>()
        ?.session;
    if (identical(session, _session)) return;
    _removeGuard?.call();
    _session = session;
    _removeGuard = session?.registerBackGuard(() => widget.canPop);
  }

  @override
  void dispose() {
    _removeGuard?.call();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      PopScope(canPop: widget.canPop, child: widget.child);
}

void closeToolbarPopover<T>(BuildContext context, [T? result]) {
  final scope = context.getInheritedWidgetOfExactType<ToolbarPopoverScope>();
  if (scope != null) {
    scope.session.close(result);
  } else {
    Navigator.of(context).pop(result);
  }
}

class _ToolbarPopoverContent extends StatefulWidget {
  const _ToolbarPopoverContent({super.key, required this.session});
  final ToolbarPopoverSession session;
  @override
  State<_ToolbarPopoverContent> createState() => _ToolbarPopoverContentState();
}

class _ToolbarPopoverContentState extends State<_ToolbarPopoverContent> {
  @override
  void initState() {
    super.initState();
    widget.session._mounted = true;
  }

  @override
  void dispose() {
    widget.session._mounted = false;
    // Descendant controllers finish unmounting in the same finalizeTree pass.
    scheduleMicrotask(widget.session._complete);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ToolbarPopoverScope(
    session: widget.session,
    child: InheritedToolbarPopover(
      child: Shortcuts(
        shortcuts: const {
          SingleActivator(LogicalKeyboardKey.escape): DismissIntent(),
        },
        child: Actions(
          actions: {
            DismissIntent: CallbackAction<DismissIntent>(
              onInvoke: (_) {
                widget.session.dismiss();
                return null;
              },
            ),
          },
          child: Builder(builder: widget.session.builder),
        ),
      ),
    ),
  );
}

/// [horizontal] describes a side connection, rather than the toolbar's axis.
Path connectedToolbarPanelPath(
  Offset anchor,
  Rect panel,
  bool horizontal, {
  double highlightRadius = toolbarHighlightRadius,
  bool roundedSource = true,
  bool matchPanelEdge = false,
}) {
  final attach = horizontal
      ? Offset(
          panel.center.dx > anchor.dx ? panel.left : panel.right,
          anchor.dy,
        )
      : Offset(
          anchor.dx,
          panel.center.dy > anchor.dy ? panel.top : panel.bottom,
        );
  // The body retains all four outside corners. Clamp the attachment to its
  // straight edge, bending the neck when the source is near a screen boundary.
  // Positive Y points from source to panel in all four directions.
  final normal = horizontal
      ? Offset(panel.center.dx > anchor.dx ? 1 : -1, 0)
      : Offset(0, panel.center.dy > anchor.dy ? 1 : -1);
  final tangent = horizontal ? const Offset(0, 1) : const Offset(1, 0);
  double along(Offset point, Offset axis) =>
      point.dx * axis.dx + point.dy * axis.dy;
  final origin = along(anchor, normal);
  final edge = along(attach, normal), center = along(anchor, tangent);
  final far = edge + (horizontal ? panel.width : panel.height);
  final clearNeck = edge - origin - highlightRadius;
  final bodyRadius = math.min(26.0, math.min(panel.width, panel.height) / 2);
  final start = horizontal ? panel.top : panel.left;
  final end = horizontal ? panel.bottom : panel.right;
  final axes = Matrix4.identity()
    ..setEntry(0, 0, tangent.dx)
    ..setEntry(1, 0, tangent.dy)
    ..setEntry(0, 1, normal.dx)
    ..setEntry(1, 1, normal.dy);
  if (matchPanelEdge) {
    // A single row and its source share the whole edge. Keeping this as one
    // contour avoids a pinched neck even while the panel scales in or out.
    final half = (end - start) / 2;
    final radius = math.min(bodyRadius, half);
    final left = center - half, right = center + half;
    final middle = (origin + edge) / 2;
    final path = Path()..moveTo(left, origin);
    if ((left - start).abs() < .5) {
      path.lineTo(start, edge);
    } else {
      path.cubicTo(left, middle, start, middle, start, edge);
    }
    path
      ..lineTo(start, far - radius)
      ..arcToPoint(
        Offset(start + radius, far),
        radius: Radius.circular(radius),
        clockwise: false,
      )
      ..lineTo(end - radius, far)
      ..arcToPoint(
        Offset(end, far - radius),
        radius: Radius.circular(radius),
        clockwise: false,
      )
      ..lineTo(end, edge);
    if ((right - end).abs() < .5) {
      path.lineTo(right, origin);
    } else {
      path.cubicTo(end, middle, right, middle, right, origin);
    }
    if (roundedSource) {
      path.arcToPoint(
        Offset(left, origin),
        radius: Radius.circular(half),
        clockwise: false,
      );
    } else {
      path.lineTo(left, origin);
    }
    return (path..close()).transform(axes.storage);
  }
  final straight = math.max(0.0, end - start - 2 * bodyRadius);
  final fillet = math.max(
    0.0,
    math.min(
      8.0,
      math.min(
        clearNeck,
        math.max(
          math.min(2.0, straight / 4),
          (straight - highlightRadius * 2) / 2,
        ),
      ),
    ),
  );
  final neckRadius = math.min(
    highlightRadius,
    math.max(0.0, straight / 2 - fillet),
  );
  final inset = bodyRadius + neckRadius + fillet;
  final joinCenter = center.clamp(start + inset, end - inset);
  final left = center - highlightRadius, right = center + highlightRadius;
  final joinLeft = joinCenter - neckRadius, joinRight = joinCenter + neckRadius;
  final middle = (origin + edge - fillet) / 2;
  final path = Path()..moveTo(left, origin);
  if (roundedSource) {
    path.arcToPoint(
      Offset(right, origin),
      radius: Radius.circular(highlightRadius),
    );
  } else {
    path.lineTo(right, origin);
  }
  if (right == joinRight) {
    path.lineTo(joinRight, edge - fillet);
  } else {
    path.cubicTo(right, middle, joinRight, middle, joinRight, edge - fillet);
  }
  if (fillet > 0) {
    path.arcToPoint(
      Offset(joinRight + fillet, edge),
      radius: Radius.circular(fillet),
      clockwise: false,
    );
  }
  path.lineTo(end - bodyRadius, edge);
  path.arcToPoint(
    Offset(end, edge + bodyRadius),
    radius: Radius.circular(bodyRadius),
  );
  path.lineTo(end, far - bodyRadius);
  path.arcToPoint(
    Offset(end - bodyRadius, far),
    radius: Radius.circular(bodyRadius),
  );
  path.lineTo(start + bodyRadius, far);
  path.arcToPoint(
    Offset(start, far - bodyRadius),
    radius: Radius.circular(bodyRadius),
  );
  path.lineTo(start, edge + bodyRadius);
  path.arcToPoint(
    Offset(start + bodyRadius, edge),
    radius: Radius.circular(bodyRadius),
  );
  path.lineTo(joinLeft - fillet, edge);
  if (fillet > 0) {
    path.arcToPoint(
      Offset(joinLeft, edge - fillet),
      radius: Radius.circular(fillet),
      clockwise: false,
    );
  }
  if (left == joinLeft) {
    path.lineTo(left, origin);
  } else {
    path.cubicTo(joinLeft, middle, left, middle, left, origin);
  }
  path.close();
  return path.transform(axes.storage);
}

Future<T?> showToolbarPopover<T>({
  required BuildContext context,
  required Rect anchor,
  Rect? toolbar,
  required WidgetBuilder builder,
  Axis axis = Axis.horizontal,
  bool alignToEnd = false,
  bool anchorIsRegion = false,
  String? semanticLabel,
}) async {
  final host = ToolbarPopoverHost.maybeOf(context);
  final source = host?.resolveAnchor(anchor);
  if (host != null && source != null) {
    return (await host.open(source, builder)) as T?;
  }
  final navigator = Navigator.of(context, rootNavigator: true);
  final route = _ToolbarPopoverRoute<T>(
    anchor: anchor,
    toolbar: toolbar ?? anchor,
    builder: builder,
    axis: axis,
    alignToEnd: alignToEnd,
    anchorIsRegion: anchorIsRegion,
    semanticLabel: semanticLabel,
    style: noteMenuAnimationStyle(context),
    themes: InheritedTheme.capture(from: context, to: navigator.context),
    label: MaterialLocalizations.of(context).modalBarrierDismissLabel,
  );
  final result = await navigator.push<T>(route);
  await route.completed;
  return result;
}

/// Command selection is observable before the first exit frame. Editing
/// popovers continue using [showToolbarPopover] and its unmount transaction.
Future<T?> showToolbarCommand<T>({
  required BuildContext context,
  required Rect anchor,
  Rect? toolbar,
  required Widget Function(BuildContext, ValueChanged<T>) builder,
  Axis axis = Axis.horizontal,
  bool alignToEnd = false,
  bool anchorIsRegion = false,
  String? semanticLabel,
}) {
  final selection = Completer<T?>();
  final lifetime = showToolbarPopover<T>(
    context: context,
    anchor: anchor,
    toolbar: toolbar,
    axis: axis,
    alignToEnd: alignToEnd,
    anchorIsRegion: anchorIsRegion,
    semanticLabel: semanticLabel,
    builder: (menuContext) {
      final session = menuContext
          .getInheritedWidgetOfExactType<ToolbarPopoverScope>()
          ?.session;
      final route = ModalRoute.of(menuContext);
      return builder(menuContext, (value) {
        if (selection.isCompleted ||
            !menuContext.mounted ||
            route?.isCurrent == false ||
            session?.isOpen == false ||
            (route is PopupRoute &&
                route.animation?.status != AnimationStatus.completed)) {
          return;
        }
        selection.complete(value);
        // The command continuation runs first. Close the captured instance,
        // even if that command opens another panel or native picker.
        scheduleMicrotask(() {
          if (session != null) {
            session.close(value);
          } else if (route is _ToolbarPopoverRoute<T>) {
            route.closeCommand(value);
          }
        });
      });
    },
  );
  unawaited(
    lifetime.then<void>(
      (_) {
        if (!selection.isCompleted) selection.complete(null);
      },
      onError: (Object error, StackTrace stack) {
        if (!selection.isCompleted) {
          selection.completeError(error, stack);
        } else {
          FlutterError.reportError(
            FlutterErrorDetails(exception: error, stack: stack),
          );
        }
      },
    ),
  );
  return selection.future;
}

class _ToolbarPopoverRoute<T> extends PopupRoute<T> {
  _ToolbarPopoverRoute({
    required this.anchor,
    required this.toolbar,
    required this.builder,
    required this.axis,
    required this.style,
    required this.themes,
    required this.label,
    this.alignToEnd = false,
    this.anchorIsRegion = false,
    this.semanticLabel,
  });

  final Rect anchor, toolbar;
  final WidgetBuilder builder;
  final Axis axis;
  final AnimationStyle style;
  final CapturedThemes themes;
  final String label;
  final bool alignToEnd;
  final bool anchorIsRegion;
  final String? semanticLabel;
  final _contentKey = GlobalKey();

  void closeCommand(T value) {
    if (!isActive) return;
    if (isCurrent) {
      navigator!.pop(value);
    } else {
      // A command may already have pushed its next route. Preserve this menu's
      // reverse animation without popping that new route.
      controller!.reverse().whenCompleteOrCancel(() {
        if (isActive) navigator?.removeRoute(this, value);
      });
    }
  }

  @override
  AnimationController createAnimationController() => AnimationController(
    vsync: navigator!,
    duration: transitionDuration,
    reverseDuration: reverseTransitionDuration,
    animationBehavior: AnimationBehavior.preserve,
  );

  @override
  Color? get barrierColor => null;
  @override
  bool get barrierDismissible => true;
  @override
  String get barrierLabel => label;
  @override
  Duration get transitionDuration => style.duration ?? Duration.zero;
  @override
  Duration get reverseTransitionDuration =>
      style.reverseDuration ?? Duration.zero;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => themes.wrap(
    InheritedToolbarPopover(
      child: Builder(
        builder: (context) => Shortcuts(
          shortcuts: const {
            SingleActivator(LogicalKeyboardKey.escape): DismissIntent(),
          },
          child: Actions(
            actions: {
              DismissIntent: CallbackAction<DismissIntent>(
                onInvoke: (_) {
                  if (isCurrent) Navigator.of(context).maybePop();
                  return null;
                },
              ),
            },
            child: AnimatedBuilder(
              animation: animation,
              builder: (context, child) {
                final media = MediaQuery.of(context);
                final safe = EdgeInsets.fromLTRB(
                  math.max(media.padding.left, media.viewInsets.left) + 12,
                  math.max(media.padding.top, media.viewInsets.top) + 12,
                  math.max(media.padding.right, media.viewInsets.right) + 12,
                  math.max(media.padding.bottom, media.viewInsets.bottom) + 12,
                );
                final layout = _PopoverLayout(
                  anchor,
                  toolbar,
                  axis,
                  safe,
                  alignToEnd: alignToEnd,
                  anchorIsRegion: anchorIsRegion,
                  singleMenuItem: () {
                    final content = _contentKey.currentContext
                        ?.findRenderObject();
                    return content != null && noteMenuHasSingleEntry(content);
                  },
                );
                final active =
                    animation.status == AnimationStatus.completed && isCurrent;
                final t =
                    (animation.status == AnimationStatus.reverse
                            ? (style.reverseCurve ?? Curves.easeInCubic)
                            : (style.curve ?? Curves.easeOutCubic))
                        .transform(animation.value);
                return IgnorePointer(
                  ignoring: !active,
                  child: ExcludeFocus(
                    excluding: !active,
                    child: ExcludeSemantics(
                      excluding: !active,
                      child: CustomPaint(
                        foregroundPainter: _PopoverOutline(layout, t),
                        child: ClipPath(
                          clipper: _PopoverClipper(layout),
                          child: BackdropFilter(
                            filter: NoteGlassSurface.filterFor(
                              t,
                              brightness: Theme.of(context).brightness,
                            ),
                            child: ColoredBox(
                              color: NoteGlassSurface.backgroundOf(context)
                                  .withValues(
                                    alpha:
                                        NoteGlassSurface.backgroundOf(context)
                                            .a *
                                        t,
                                  ),
                              child: NoteGlassSurface(
                                radius: 0,
                                paintBackground: false,
                                borderColor: Colors.transparent,
                                child: CustomSingleChildLayout(
                                  delegate: layout,
                                  child: Opacity(
                                    opacity: t,
                                    child: Semantics(
                                      scopesRoute: true,
                                      namesRoute: semanticLabel != null,
                                      label: semanticLabel,
                                      explicitChildNodes: true,
                                      child: FocusTraversalGroup(child: child!),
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
                );
              },
              child: KeyedSubtree(
                key: _contentKey,
                child: Builder(builder: builder),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

class _PopoverLayout extends SingleChildLayoutDelegate {
  _PopoverLayout(
    this.anchor,
    this.toolbar,
    this.axis,
    this.safe, {
    this.alignToEnd = false,
    this.anchorIsRegion = false,
    required this.singleMenuItem,
  });
  final Rect anchor, toolbar;
  final Axis axis;
  final EdgeInsets safe;
  final bool alignToEnd;
  final bool anchorIsRegion;
  final bool Function() singleMenuItem;
  final panelBounds = ValueNotifier<Rect>(Rect.zero);
  Rect get panel => panelBounds.value;
  bool get side => axis == Axis.vertical;
  bool positive = true;
  static const gap = 28.0;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final width = math.max(0.0, constraints.maxWidth - safe.horizontal);
    final height = math.max(0.0, constraints.maxHeight - safe.vertical);
    final before = side
        ? toolbar.left - safe.left - gap
        : toolbar.top - safe.top - gap;
    final after = side
        ? constraints.maxWidth - safe.right - toolbar.right - gap
        : constraints.maxHeight - safe.bottom - toolbar.bottom - gap;
    positive = after >= before;
    final available = math.max(0.0, math.max(before, after));
    return BoxConstraints(
      maxWidth: side ? math.min(width, available) : width,
      maxHeight: side ? height : math.min(height, available),
    );
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final x = side
        ? (positive
              ? toolbar.right + gap
              : toolbar.left - gap - childSize.width)
        : (alignToEnd
              ? math.max(anchor.right + 26, anchor.center.dx + 50) -
                    childSize.width
              : anchor.center.dx - childSize.width / 2);
    final y = side
        ? anchor.center.dy - childSize.height / 2
        : (positive
              ? toolbar.bottom + gap
              : toolbar.top - gap - childSize.height);
    final position = Offset(
      x.clamp(
        safe.left,
        math.max(safe.left, size.width - safe.right - childSize.width),
      ),
      y.clamp(
        safe.top,
        math.max(safe.top, size.height - safe.bottom - childSize.height),
      ),
    );
    panelBounds.value = position & childSize;
    return position;
  }

  Offset get connection => !anchorIsRegion
      ? anchor.center
      : side
      ? Offset(positive ? anchor.right : anchor.left, anchor.center.dy)
      : Offset(anchor.center.dx, positive ? anchor.bottom : anchor.top);

  Path get path => connectedToolbarPanelPath(
    connection,
    panel,
    side,
    roundedSource: !anchorIsRegion,
    matchPanelEdge: side && !anchorIsRegion && singleMenuItem(),
    highlightRadius: anchorIsRegion
        ? math.min(
            toolbarHighlightRadius,
            (side ? anchor.height : anchor.width) / 2,
          )
        : toolbarHighlightRadius,
  );
  Path get glassPath =>
      Path.combine(PathOperation.difference, path, Path()..addRect(toolbar));

  @override
  bool shouldRelayout(_PopoverLayout oldDelegate) => true;
}

class _PopoverClipper extends CustomClipper<Path> {
  _PopoverClipper(this.layout) : super(reclip: layout.panelBounds);
  final _PopoverLayout layout;
  @override
  Path getClip(Size size) => layout.glassPath;
  @override
  bool shouldReclip(_PopoverClipper oldClipper) => true;
}

class _PopoverOutline extends CustomPainter {
  _PopoverOutline(this.layout, this.opacity)
    : super(repaint: layout.panelBounds);
  final _PopoverLayout layout;
  final double opacity;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    if (layout.anchorIsRegion) {
      // A thumbnail is a source region, not a round toolbar button. Its
      // connection starts at the visible edge; no cap is drawn over its paper.
      canvas.clipRect(layout.anchor, clipOp: ui.ClipOp.difference);
    }
    canvas.drawPath(
      layout.path,
      Paint()
        ..color = const Color(0xff3b82f6).withValues(alpha: opacity)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_PopoverOutline oldDelegate) => true;
}
