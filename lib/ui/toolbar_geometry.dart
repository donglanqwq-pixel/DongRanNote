import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// The laid-out toolbar surface, in the coordinate space of its overlay.
class FloatingToolbarGeometry extends ChangeNotifier {
  final GlobalKey surfaceKey = GlobalKey();
  final _widgetChanges = ChangeNotifier();
  bool _notificationPending = false;
  bool _disposed = false;

  /// Build-safe updates for widget consumers. Render-layout consumers listen
  /// to this geometry directly so they can react in the current frame.
  Listenable get widgetChanges => _widgetChanges;

  Rect? boundsIn(RenderBox ancestor) {
    final surface = surfaceKey.currentContext?.findRenderObject();
    if (surface is! _ToolbarSurfaceBox ||
        !surface.attached ||
        surface.laidOutSize == null ||
        !ancestor.attached ||
        !ancestor.hasSize) {
      return null;
    }
    return MatrixUtils.transformRect(
      surface.getTransformTo(ancestor),
      Offset.zero & surface.laidOutSize!,
    );
  }

  /// Invalidate sibling layout immediately. Widget rebuilds are deferred only
  /// when the current frame is already building, laying out, or painting.
  void invalidate() {
    if (_disposed) return;
    notifyListeners();
    if (_disposed) return;
    final scheduler = SchedulerBinding.instance;
    if (scheduler.schedulerPhase != SchedulerPhase.persistentCallbacks) {
      _widgetChanges.notifyListeners();
      return;
    }
    if (_notificationPending) return;
    _notificationPending = true;
    scheduler.addPostFrameCallback((_) {
      _notificationPending = false;
      if (!_disposed) _widgetChanges.notifyListeners();
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _widgetChanges.dispose();
    super.dispose();
  }
}

/// Records its own layout size so sibling layout can read it legally.
/// The transform is still resolved live, after the Stack places the surface.
class FloatingToolbarSurface extends SingleChildRenderObjectWidget {
  const FloatingToolbarSurface({super.key, required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _ToolbarSurfaceBox();
}

class _ToolbarSurfaceBox extends RenderProxyBox {
  Size? laidOutSize;

  @override
  void performLayout() {
    super.performLayout();
    laidOutSize = size;
  }
}
