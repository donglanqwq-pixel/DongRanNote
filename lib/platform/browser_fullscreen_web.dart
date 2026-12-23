import 'dart:js_interop';

import 'package:web/web.dart' as web;

import 'browser_fullscreen_types.dart';

BrowserFullscreen createBrowserFullscreen() => _WebFullscreen();

class _WebFullscreen extends BrowserFullscreen {
  late final JSFunction _changed;
  bool _disposed = false;
  _WebFullscreen() {
    _changed = ((web.Event _) {
      if (!_disposed) notifyListeners();
    }).toJS;
    web.document.addEventListener('fullscreenchange', _changed);
  }
  @override
  bool get available => true;
  @override
  bool get active {
    try {
      return web.document.fullscreenElement != null;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<FullscreenResult> toggle() async {
    try {
      if (active) {
        await web.document.exitFullscreen().toDart;
      } else {
        if (!web.document.fullscreenEnabled ||
            web.document.documentElement == null) {
          return FullscreenResult.unsupported;
        }
        // No asynchronous work before this request: transient user activation
        // must still be present. No retry, prefixed API or permission bypass.
        await web.document.documentElement!.requestFullscreen().toDart;
      }
      if (!_disposed) notifyListeners();
      return FullscreenResult.changed;
    } catch (_) {
      return FullscreenResult.denied;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    web.document.removeEventListener('fullscreenchange', _changed);
    super.dispose();
  }
}
