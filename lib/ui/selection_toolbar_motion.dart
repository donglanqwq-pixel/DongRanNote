import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import 'selection_toolbar_layout.dart';

/// Positions against live geometry in layout, and never paints an unsafe frame.
class SelectionToolbarMotion extends StatefulWidget {
  const SelectionToolbarMotion({
    super.key,
    required this.delegate,
    required this.child,
    this.onLayout,
  });
  final SelectionToolbarLayout delegate;
  final Widget child;
  final ValueChanged<Rect?>? onLayout;
  @override
  State<SelectionToolbarMotion> createState() => _SelectionToolbarMotionState();
}

class _SelectionToolbarMotionState extends State<SelectionToolbarMotion>
    with SingleTickerProviderStateMixin {
  late final Ticker ticker = createTicker((elapsed) {
    final delta = elapsed - previous;
    previous = elapsed;
    box?.advance(delta.inMicroseconds / 1000);
  });
  final focusGate = FocusNode(skipTraversal: true, canRequestFocus: false);
  void updateInteractivity(bool interactive) {
    focusGate.descendantsAreFocusable = interactive;
    focusGate.descendantsAreTraversable = interactive;
  }

  Duration previous = Duration.zero;
  _MotionBox? box;
  bool scheduled = false;
  void schedule() {
    if (scheduled) return;
    scheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      scheduled = false;
      if (!mounted) return;
      if (box?.moving == true) {
        if (!ticker.isActive) {
          previous = Duration.zero;
          ticker.start();
        }
      } else {
        ticker.stop();
      }
    });
  }

  @override
  Widget build(BuildContext context) => Focus.withExternalFocusNode(
    focusNode: focusGate,
    child: _MotionRenderWidget(
      key: const ValueKey('selection-toolbar-motion-layout'),
      delegate: widget.delegate,
      connect: (value) => box = value,
      schedule: schedule,
      updateInteractivity: updateInteractivity,
      onLayout: widget.onLayout,
      child: widget.child,
    ),
  );
  @override
  void dispose() {
    ticker.dispose();
    focusGate.dispose();
    super.dispose();
  }
}

class _MotionRenderWidget extends SingleChildRenderObjectWidget {
  const _MotionRenderWidget({
    super.key,
    required this.delegate,
    required this.connect,
    required this.schedule,
    required this.updateInteractivity,
    required this.onLayout,
    required super.child,
  });
  final SelectionToolbarLayout delegate;
  final ValueChanged<_MotionBox> connect;
  final VoidCallback schedule;
  final ValueChanged<bool> updateInteractivity;
  final ValueChanged<Rect?>? onLayout;
  @override
  _MotionBox createRenderObject(BuildContext context) {
    final result = _MotionBox(
      delegate,
      schedule,
      updateInteractivity,
      onLayout,
    );
    connect(result);
    return result;
  }

  @override
  void updateRenderObject(BuildContext context, _MotionBox renderObject) {
    connect(renderObject);
    renderObject.update(delegate, onLayout);
  }
}

class _MotionBox extends RenderShiftedBox {
  _MotionBox(
    this.delegate,
    this.schedule,
    this.updateInteractivity,
    this.onLayout,
  ) : super(null);
  static const _followTimeMilliseconds = 48.0;
  static const _settleDistance = .75;
  SelectionToolbarLayout delegate;
  final VoidCallback schedule;
  final ValueChanged<bool> updateInteractivity;
  ValueChanged<Rect?>? onLayout;
  Offset? position;
  double opacity = 1, _delta = 0;
  bool moving = false;

  void update(SelectionToolbarLayout value, ValueChanged<Rect?>? onLayout) {
    if (attached && value.geometry != delegate.geometry) {
      delegate.geometry.removeListener(markNeedsLayout);
      value.geometry.addListener(markNeedsLayout);
    }
    delegate = value;
    this.onLayout = onLayout;
    markNeedsLayout();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    delegate.geometry.addListener(markNeedsLayout);
  }

  @override
  void detach() {
    delegate.geometry.removeListener(markNeedsLayout);
    super.detach();
  }

  void advance(double delta) {
    _delta += delta;
    markNeedsLayout();
  }

  bool safe(Offset p) => delegate.isSafe(size, p & child!.size);

  @override
  void performLayout() {
    size = constraints.biggest;
    child!.layout(
      delegate.getConstraintsForChild(constraints),
      parentUsesSize: true,
    );
    final childSize = child!.size;
    final target = delegate.getPositionForChild(size, childSize);
    moving = false;
    if (position == null || !safe(target)) {
      position = target;
    } else {
      final current = safe(position!)
          ? position!
          : delegate.recover(size, childSize, position!, target);
      final waypoint = delegate.nextWaypoint(size, childSize, current, target);
      final remaining = (waypoint - current).distance;
      if (remaining <= _settleDistance) {
        position = waypoint;
        moving = waypoint != current && waypoint != target;
      } else {
        final fraction = 1 - math.exp(-_delta / _followTimeMilliseconds);
        final next = Offset.lerp(current, waypoint, fraction)!;
        position = safe(next) ? next : current;
        moving = true;
      }
    }
    _delta = 0;
    opacity = safe(position!) ? 1 : 0;
    (child!.parentData! as BoxParentData).offset = position!;
    onLayout?.call(opacity == 1 ? position! & childSize : null);
    updateInteractivity(!moving && opacity == 1);
    markNeedsSemanticsUpdate();
    schedule();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (opacity == 0) return;
    super.paint(context, offset);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      !moving &&
      opacity == 1 &&
      safe(this.position!) &&
      super.hitTestChildren(result, position: position);
  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    if (!moving && opacity == 1) super.visitChildrenForSemantics(visitor);
  }
}
