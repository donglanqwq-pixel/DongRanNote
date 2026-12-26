import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import 'library_note_drag.dart' show libraryItemDragSlop, libraryItemLift;

/// Observes a quick left swipe without competing with scrolling or item holds.
class LibraryDrawerSwipe extends StatefulWidget {
  const LibraryDrawerSwipe({
    super.key,
    required this.enabled,
    required this.canOpen,
    required this.onOpen,
    required this.child,
  });

  final bool enabled;
  final bool Function() canOpen;
  final VoidCallback onOpen;
  final Widget child;

  @override
  State<LibraryDrawerSwipe> createState() => _LibraryDrawerSwipeState();
}

class _LibraryDrawerSwipeState extends State<LibraryDrawerSwipe> {
  int? _pointer;
  Offset _start = Offset.zero;
  Duration _startedAt = Duration.zero;
  bool _horizontal = false;

  void _reset() {
    _pointer = null;
    _horizontal = false;
  }

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.translucent,
    onPointerDown: (event) {
      if (_pointer != null) {
        _reset();
        return;
      }
      if (!widget.enabled ||
          !widget.canOpen() ||
          event.kind != PointerDeviceKind.touch) {
        return;
      }
      _pointer = event.pointer;
      _start = event.position;
      _startedAt = event.timeStamp;
    },
    onPointerMove: (event) {
      if (_pointer != event.pointer) return;
      final delta = event.position - _start;
      if (!_horizontal && delta.distance <= libraryItemDragSlop) return;
      if ((!_horizontal && event.timeStamp - _startedAt >= libraryItemLift) ||
          -delta.dx <= delta.dy.abs() * 1.5 ||
          !widget.canOpen()) {
        _reset();
        return;
      }
      _horizontal = true;
    },
    onPointerCancel: (event) {
      if (_pointer == event.pointer) _reset();
    },
    onPointerUp: (event) {
      if (_pointer != event.pointer) return;
      final delta = event.position - _start;
      final open =
          _horizontal &&
          widget.enabled &&
          widget.canOpen() &&
          -delta.dx >= 42 &&
          -delta.dx > delta.dy.abs() * 1.5;
      _reset();
      if (open) {
        // Let the Scaffold finish handling this same release before opening.
        scheduleMicrotask(() {
          if (mounted && widget.enabled && widget.canOpen()) widget.onOpen();
        });
      }
    },
    child: widget.child,
  );
}
