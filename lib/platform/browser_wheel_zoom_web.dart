import 'dart:js_interop';
import 'dart:ui';

import 'package:web/web.dart' as web;

/// Browser trackpad pinch produces ctrl+wheel without keyboard key events.
/// Consume it only when the canvas accepts the location, before Flutter's
/// wheel listener, so neither the page nor the canvas zooms a second time.
VoidCallback installBrowserWheelZoom(bool Function(Offset, double) onZoom) {
  final listener = ((web.WheelEvent event) {
    if (!event.ctrlKey || event.deltaY == 0 || !event.deltaY.isFinite) return;
    final units = switch (event.deltaMode) {
      1 => 16.0,
      2 => web.window.innerHeight.toDouble(),
      _ => 1.0,
    };
    if (onZoom(
      Offset(event.clientX.toDouble(), event.clientY.toDouble()),
      event.deltaY * units,
    )) {
      event.preventDefault();
      event.stopImmediatePropagation();
    }
  }).toJS;
  web.window.addEventListener(
    'wheel',
    listener,
    web.AddEventListenerOptions(capture: true, passive: false),
  );
  return () => web.window.removeEventListener(
    'wheel',
    listener,
    web.EventListenerOptions(capture: true),
  );
}
