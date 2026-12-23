import 'package:flutter/foundation.dart';

enum FullscreenResult { changed, unsupported, denied }

/// Document fullscreen is distinct from immersive Flutter toolbars.
abstract class BrowserFullscreen extends ChangeNotifier {
  bool get available;
  bool get active;

  /// Call directly from a button gesture, before awaiting unrelated work.
  Future<FullscreenResult> toggle();
}
