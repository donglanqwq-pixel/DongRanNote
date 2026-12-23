import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../platform/browser_page_context_menu.dart';

/// Registers reorder on down, but starts it only after a held pointer moves.
/// A stationary hold opens the page menu on release instead.
class PageThumbnailGesture extends StatefulWidget {
  const PageThumbnailGesture({
    super.key,
    required this.index,
    required this.onMenu,
    required this.child,
    this.enabled = true,
  });
  final int index;
  final ValueChanged<Rect> onMenu;
  final Widget child;
  final bool enabled;
  @override
  State<PageThumbnailGesture> createState() => _PageThumbnailGestureState();
}

class _PageThumbnailGestureState extends State<PageThumbnailGesture> {
  final _presses = <int, _ThumbnailPress>{};
  final _menuTarget = GlobalKey();
  late final VoidCallback _removeBrowserMenu;

  @override
  void initState() {
    super.initState();
    _removeBrowserMenu = installPageContextMenu(_browserMenu);
  }

  bool _browserMenu(Offset position) {
    if (!mounted ||
        !widget.enabled ||
        ModalRoute.isCurrentOf(context) == false) {
      return false;
    }
    final target = _menuTarget.currentContext?.findRenderObject();
    final bounds = _visibleBounds();
    if (target == null || bounds == null || !bounds.contains(position)) {
      return false;
    }
    // A retained offstage workspace or an overlapping toolbar can still
    // have layout bounds. Only a preview in the actual hit path owns this.
    final hit = HitTestResult();
    GestureBinding.instance.hitTestInView(
      hit,
      position,
      View.of(context).viewId,
    );
    if (!hit.path.any((entry) => identical(entry.target, target))) return false;
    widget.onMenu(bounds);
    return true;
  }

  @override
  void dispose() {
    _removeBrowserMenu();
    super.dispose();
  }

  Rect? _visibleBounds() {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return null;
    var bounds = box.localToGlobal(Offset.zero) & box.size;
    final viewport = RenderAbstractViewport.maybeOf(box);
    if (viewport is RenderBox) {
      final viewportBox = viewport as RenderBox;
      bounds = bounds.intersect(
        viewportBox.localToGlobal(Offset.zero) & viewportBox.size,
      );
    }
    final media = MediaQuery.of(context);
    final safe = Rect.fromLTRB(
      media.padding.left + 8,
      media.padding.top + 8,
      media.size.width - media.padding.right - 8,
      media.size.height - media.padding.bottom - 8,
    );
    bounds = bounds.intersect(safe);
    return bounds.isEmpty ? null : bounds;
  }

  void _openMenu() {
    if (!widget.enabled) return;
    final bounds = _visibleBounds();
    if (bounds != null) widget.onMenu(bounds);
  }

  void _release(PointerUpEvent event) {
    final press = _presses[event.pointer];
    if (press == null || !press.held || press.dragging || press.cancelled) {
      return;
    }
    // Pointer routing first retires the reorder recognizer. The route opens
    // afterward, so a normal release cannot leave a pending reorder behind.
    scheduleMicrotask(() {
      if (mounted) _openMenu();
    });
  }

  @override
  Widget build(BuildContext context) => Actions(
    actions: <Type, Action<Intent>>{
      _PageMenuIntent: CallbackAction<_PageMenuIntent>(
        onInvoke: (_) {
          _openMenu();
          return null;
        },
      ),
    },
    child: Shortcuts(
      shortcuts: const <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.contextMenu): _PageMenuIntent(),
        SingleActivator(LogicalKeyboardKey.f10, shift: true): _PageMenuIntent(),
      },
      child: Semantics(
        onLongPress: widget.enabled ? _openMenu : null,
        child: Listener(
          key: _menuTarget,
          onPointerUp: _release,
          onPointerCancel: (event) {
            _presses[event.pointer]?.cancelled = true;
          },
          child: _PageReorderListener(
            index: widget.index,
            enabled: widget.enabled,
            onCreate: (pointer, press) => _presses[pointer] = press,
            onDispose: (pointer) => _presses.remove(pointer),
            child: GestureDetector(
              onSecondaryTapUp: kIsWeb || !widget.enabled
                  ? null
                  : (_) => _openMenu(),
              child: widget.child,
            ),
          ),
        ),
      ),
    ),
  );
}

class _PageMenuIntent extends Intent {
  const _PageMenuIntent();
}

class _ThumbnailPress {
  bool held = false, dragging = false, cancelled = false;
}

class _PageReorderListener extends ReorderableDragStartListener {
  const _PageReorderListener({
    required super.index,
    required super.child,
    required super.enabled,
    required this.onCreate,
    required this.onDispose,
  });
  final void Function(int, _ThumbnailPress) onCreate;
  final ValueChanged<int> onDispose;
  @override
  MultiDragGestureRecognizer createRecognizer() => _ThumbnailRecognizer(
    debugOwner: this,
    onCreate: onCreate,
    onDispose: onDispose,
  );
}

class _ThumbnailRecognizer extends MultiDragGestureRecognizer {
  _ThumbnailRecognizer({
    required super.debugOwner,
    required this.onCreate,
    required this.onDispose,
  });
  final void Function(int, _ThumbnailPress) onCreate;
  final ValueChanged<int> onDispose;
  @override
  MultiDragPointerState createNewPointerState(PointerDownEvent event) {
    final press = _ThumbnailPress();
    onCreate(event.pointer, press);
    return _ThumbnailPointerState(
      event.position,
      event.kind,
      gestureSettings,
      press,
      () => onDispose(event.pointer),
    );
  }

  @override
  String get debugDescription => 'page hold menu or reorder';
}

class _ThumbnailPointerState extends MultiDragPointerState {
  _ThumbnailPointerState(
    super.initialPosition,
    super.kind,
    super.gestureSettings,
    this.press,
    this.onDispose,
  ) {
    _timer = Timer(const Duration(milliseconds: 500), _hold);
  }
  static const _dragSlop = 12.0;
  final _ThumbnailPress press;
  final VoidCallback onDispose;
  Timer? _timer;
  GestureMultiDragStartCallback? _starter;

  void _hold() {
    _timer = null;
    if (press.cancelled) return;
    press.held = true;
    if (_starter == null) resolve(GestureDisposition.accepted);
    _startIfMoved();
  }

  void _startIfMoved() {
    if (!press.held ||
        press.dragging ||
        _starter == null ||
        pendingDelta == null ||
        pendingDelta!.distance <= _dragSlop) {
      return;
    }
    press.dragging = true;
    final starter = _starter!;
    _starter = null;
    starter(initialPosition);
  }

  @override
  void accepted(GestureMultiDragStartCallback starter) {
    _starter = starter;
    _startIfMoved();
  }

  @override
  void checkForResolutionAfterMove() {
    if (!press.held) {
      if (pendingDelta!.distance > computeHitSlop(kind, gestureSettings)) {
        _stop();
        resolve(GestureDisposition.rejected);
      }
    } else {
      _startIfMoved();
    }
  }

  void _stop() {
    press.cancelled = true;
    _timer?.cancel();
    _timer = null;
    _starter = null;
  }

  @override
  void rejected() {
    _stop();
    super.rejected();
  }

  @override
  void dispose() {
    _stop();
    onDispose();
    super.dispose();
  }
}
