import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';

const _holdTime = Duration(milliseconds: 250);
const _dragDistance = 12.0;

/// The expanded toolbar offers its drag path to both buttons and empty cells.
class ToolbarDragScope extends InheritedWidget {
  const ToolbarDragScope({
    super.key,
    required this.start,
    required this.update,
    required this.prefersScroll,
    required super.child,
  });

  final bool Function(int pointer, Offset origin) start;
  final ValueChanged<Offset> update;
  final bool Function(Offset origin, Offset delta, PointerDeviceKind kind)
  prefersScroll;

  @override
  bool updateShouldNotify(ToolbarDragScope oldWidget) => true;
}

/// Drag admission depends on distance; the clock is only for opening a menu.
class ToolbarHold extends StatelessWidget {
  const ToolbarHold({super.key, this.onMenu, required this.child});
  final VoidCallback? onMenu;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final drag = context.dependOnInheritedWidgetOfExactType<ToolbarDragScope>();
    if (onMenu == null && drag == null) return child;
    final callback = onMenu;
    final activate = callback == null
        ? null
        : () {
            HapticFeedback.lightImpact();
            callback();
          };
    return Semantics(
      onLongPress: activate,
      child: RawGestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        gestures: {
          if (drag != null)
            _ToolbarGesture:
                GestureRecognizerFactoryWithHandlers<_ToolbarGesture>(
                  _ToolbarGesture.new,
                  (recognizer) => recognizer
                    ..scope = drag
                    ..onMenu = activate,
                )
          else
            LongPressGestureRecognizer:
                GestureRecognizerFactoryWithHandlers<
                  LongPressGestureRecognizer
                >(() => LongPressGestureRecognizer(duration: _holdTime), (
                  recognizer,
                ) {
                  recognizer.onLongPress = activate;
                }),
        },
        child: child,
      ),
    );
  }
}

class _ToolbarGesture extends OneSequenceGestureRecognizer {
  late ToolbarDragScope scope;
  VoidCallback? onMenu;
  Timer? _hold;
  int? _pointer;
  Offset _origin = Offset.zero, _latest = Offset.zero;
  bool _accepted = false, _moved = false, _held = false, _opened = false;

  @override
  String get debugDescription => 'toolbar drag or tool menu';

  @override
  bool isPointerAllowed(PointerDownEvent event) =>
      _pointer == null &&
      event.buttons == kPrimaryButton &&
      super.isPointerAllowed(event);

  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    _pointer = event.pointer;
    _origin = _latest = event.position;
    if (onMenu != null) {
      _hold = Timer(_holdTime, () {
        _held = true;
        if (_accepted) {
          _openMenu();
        } else {
          resolve(GestureDisposition.accepted);
        }
      });
    }
  }

  void _openMenu() {
    if (!_held || _moved || _opened) return;
    _opened = true;
    onMenu?.call();
  }

  void _startDrag() {
    final drag = scope;
    if (drag.start(_pointer!, _origin)) {
      drag.update(_latest);
    }
  }

  @override
  void acceptGesture(int pointer) {
    if (_pointer != pointer) return;
    _accepted = true;
    if (_moved) {
      _startDrag();
    } else {
      _openMenu();
    }
  }

  @override
  void rejectGesture(int pointer) {
    if (_pointer == pointer) _clear(pointer);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event.pointer != _pointer) return;
    if (event is PointerMoveEvent) {
      _latest = event.position;
      if (!_moved) {
        final delta = _latest - _origin;
        if (delta.distanceSquared <= _dragDistance * _dragDistance) return;
        _hold?.cancel();
        if (!_accepted && scope.prefersScroll(_origin, delta, event.kind)) {
          resolve(GestureDisposition.rejected);
          return;
        }
        _moved = true;
        if (_accepted) {
          _startDrag();
        } else {
          resolve(GestureDisposition.accepted);
        }
      }
    } else if (event is PointerUpEvent || event is PointerCancelEvent) {
      if (!_accepted) resolve(GestureDisposition.rejected);
      if (_pointer == event.pointer) _clear(event.pointer);
    }
  }

  void _clear(int pointer) {
    _hold?.cancel();
    _hold = null;
    _pointer = null;
    _accepted = _moved = _held = _opened = false;
    stopTrackingPointer(pointer);
  }

  @override
  void didStopTrackingLastPointer(int pointer) {}

  @override
  void dispose() {
    _hold?.cancel();
    super.dispose();
  }
}
