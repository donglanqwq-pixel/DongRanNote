import 'package:material_ui/material_ui.dart';
import 'package:flutter/gestures.dart';

/// Responsive Flutter menu motion. This does not wrap a UIKit component.
/// Keep a short dismissal before dispatching the next action so routes don't
/// overlap.
AnimationStyle noteMenuAnimationStyle(BuildContext context) =>
    const AnimationStyle(
      duration: Duration(milliseconds: 180),
      reverseDuration: Duration(milliseconds: 120),
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );

/// Shared conditional-control lifecycle: keep the exiting subtree until its
/// final frame, disable its input immediately, and reverse from the live value.
/// Keep this widget mounted and change [visible], rather than conditionally
/// inserting/removing the wrapper itself. Null [axis] fades an overlay in place.
class NotePresence extends StatefulWidget {
  const NotePresence({
    super.key,
    required this.visible,
    required this.child,
    this.axis,
    this.alignment = Alignment.center,
    this.duration = const Duration(milliseconds: 220),
    this.reverseDuration,
    this.onDismissed,
    this.maintainState = false,
    this.prebuild = false,
  });
  final bool visible;
  final Widget child;
  final Axis? axis;
  final Alignment alignment;
  final Duration duration;
  final Duration? reverseDuration;
  final VoidCallback? onDismissed;

  /// Retained sections keep their state offstage after their first opening.
  final bool maintainState;
  final bool prebuild;

  @override
  State<NotePresence> createState() => _NotePresenceState();
}

class _NotePresenceState extends State<NotePresence>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller =
      AnimationController(
        vsync: this,
        value: widget.visible ? 1 : 0,
        animationBehavior: AnimationBehavior.preserve,
      )..addStatusListener((status) {
        if (status == AnimationStatus.dismissed && !widget.visible) {
          if (!widget.maintainState) _retained = null;
          widget.onDismissed?.call();
        }
      });
  late final Animation<double> _opacity = _controller.drive(
    CurveTween(curve: Curves.easeInOutCubic),
  );
  Widget? _retained;

  @override
  void initState() {
    super.initState();
    if (widget.visible || widget.prebuild) _retained = widget.child;
  }

  void _animate() {
    _controller.duration = widget.duration;
    _controller.reverseDuration = widget.reverseDuration ?? widget.duration;
    if (widget.visible) {
      _controller.forward();
    } else {
      _controller.reverse();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _animate();
  }

  @override
  void didUpdateWidget(NotePresence oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible ||
        widget.prebuild ||
        (widget.maintainState && _retained != null)) {
      _retained = widget.child;
    }
    if (oldWidget.visible != widget.visible ||
        oldWidget.duration != widget.duration ||
        oldWidget.reverseDuration != widget.reverseDuration) {
      _animate();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _controller,
    builder: (_, _) {
      if (_retained == null) {
        return const SizedBox.shrink();
      }
      final interactive = widget.visible && _controller.isCompleted;
      final contents = FadeTransition(
        opacity: _opacity,
        child: NoteMotionInteraction(
          enabled: interactive,
          motion: _opacity,
          child: RepaintBoundary(child: _retained!),
        ),
      );
      final layout = widget.axis == null
          ? contents
          : ClipRect(
              child: Align(
                alignment: widget.alignment,
                widthFactor: widget.axis == Axis.horizontal
                    ? _opacity.value
                    : null,
                heightFactor: widget.axis == Axis.vertical
                    ? _opacity.value
                    : null,
                child: contents,
              ),
            );
      return Offstage(
        offstage: _controller.isDismissed,
        child: TickerMode(enabled: !_controller.isDismissed, child: layout),
      );
    },
  );
}

/// The replacement counterpart to [NotePresence]. Changed content needs a
/// distinct key; outgoing content remains paintable but never actionable.
class NoteContentTransition extends StatelessWidget {
  const NoteContentTransition({
    super.key,
    required this.child,
    this.duration = const Duration(milliseconds: 220),
    this.reverseDuration,
    this.curve = Curves.easeInOutCubic,
    this.fadeThrough = false,
    this.layoutBuilder,
  });
  final Widget child;
  final Duration duration;
  final Duration? reverseDuration;
  final Curve curve;
  final bool fadeThrough;
  final AnimatedSwitcherLayoutBuilder? layoutBuilder;

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
    duration: duration,
    reverseDuration: reverseDuration,
    switchInCurve: fadeThrough ? Interval(.5, 1, curve: curve) : curve,
    switchOutCurve: fadeThrough ? Interval(.5, 1, curve: curve) : curve,
    layoutBuilder: layoutBuilder ?? AnimatedSwitcher.defaultLayoutBuilder,
    transitionBuilder: (child, animation) => AnimatedBuilder(
      animation: animation,
      child: RepaintBoundary(child: child),
      builder: (_, contents) => NoteMotionInteraction(
        enabled: animation.status == AnimationStatus.completed,
        motion: animation,
        child: FadeTransition(opacity: animation, child: contents),
      ),
    ),
    child: child,
  );
}

/// IgnorePointer only rejects new hit tests. Cancel contacts accepted before
/// dismissal too, so a late pointer-up cannot activate an exiting command.
class NoteMotionInteraction extends StatefulWidget {
  const NoteMotionInteraction({
    super.key,
    required this.enabled,
    required this.motion,
    required this.child,
  });
  final bool enabled;
  final Animation<double> motion;
  final Widget child;
  static bool enabledOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_NoteMotionScope>()?.enabled ??
      true;
  static Animation<double>? motionOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_NoteMotionScope>()?.motion;
  @override
  State<NoteMotionInteraction> createState() => _NoteMotionInteractionState();
}

class _NoteMotionInteractionState extends State<NoteMotionInteraction> {
  final _pressed = <int>{};

  void _cancelPressed() {
    for (final pointer in _pressed.toList()) {
      GestureBinding.instance.cancelPointer(pointer);
    }
    _pressed.clear();
  }

  void _status(AnimationStatus status) {
    if (status != AnimationStatus.completed) _cancelPressed();
  }

  @override
  void initState() {
    super.initState();
    widget.motion.addStatusListener(_status);
  }

  @override
  void didUpdateWidget(NoteMotionInteraction oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.motion != widget.motion) {
      oldWidget.motion.removeStatusListener(_status);
      widget.motion.addStatusListener(_status);
    }
    if (!widget.enabled) _cancelPressed();
  }

  @override
  void dispose() {
    widget.motion.removeStatusListener(_status);
    _cancelPressed();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _NoteMotionScope(
    enabled: widget.enabled && NoteMotionInteraction.enabledOf(context),
    motion: widget.motion,
    child: IgnorePointer(
      ignoring: !widget.enabled,
      child: ExcludeFocus(
        excluding: !widget.enabled,
        child: ExcludeSemantics(
          excluding: !widget.enabled,
          child: Listener(
            onPointerDown: (event) => _pressed.add(event.pointer),
            onPointerUp: (event) => _pressed.remove(event.pointer),
            onPointerCancel: (event) => _pressed.remove(event.pointer),
            child: widget.child,
          ),
        ),
      ),
    ),
  );
}

class _NoteMotionScope extends InheritedWidget {
  const _NoteMotionScope({
    required this.enabled,
    required this.motion,
    required super.child,
  });
  final bool enabled;
  final Animation<double> motion;
  @override
  bool updateShouldNotify(_NoteMotionScope oldWidget) =>
      enabled != oldWidget.enabled || motion != oldWidget.motion;
}
