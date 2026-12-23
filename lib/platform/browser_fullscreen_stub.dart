import 'browser_fullscreen_types.dart';

BrowserFullscreen createBrowserFullscreen() => _Unsupported();

class _Unsupported extends BrowserFullscreen {
  @override
  bool get available => false;
  @override
  bool get active => false;
  @override
  Future<FullscreenResult> toggle() async => FullscreenResult.unsupported;
}
