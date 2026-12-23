import 'dart:js_interop';
import 'dart:ui';

import 'package:web/web.dart' as web;

/// Keep the browser menu everywhere except the hit-tested page preview.
VoidCallback installPageContextMenu(bool Function(Offset) openMenu) {
  final listener = ((web.MouseEvent event) {
    if (event.button != 2 || event.defaultPrevented) return;
    if (openMenu(Offset(event.clientX.toDouble(), event.clientY.toDouble()))) {
      event.preventDefault();
    }
  }).toJS;
  web.window.addEventListener(
    'contextmenu',
    listener,
    web.AddEventListenerOptions(capture: true, passive: false),
  );
  return () => web.window.removeEventListener(
    'contextmenu',
    listener,
    web.EventListenerOptions(capture: true),
  );
}
