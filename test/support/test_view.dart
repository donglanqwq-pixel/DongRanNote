import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';

extension TestViewport on WidgetTester {
  /// Physical dimensions, just like TestFlutterView. An unobstructed safe
  /// area sets both insets; padding alone leaves viewPadding unchanged.
  void useView(
    Size size, {
    double pixelRatio = 1,
    FakeViewPadding? safeArea,
    FakeViewPadding? padding,
    double? textScale,
  }) {
    view.physicalSize = size;
    view.devicePixelRatio = pixelRatio;
    if (safeArea != null) view.viewPadding = safeArea;
    if (padding != null || safeArea != null) {
      view.padding = padding ?? safeArea!;
    }
    addTearDown(view.reset);
    if (textScale != null) {
      platformDispatcher.textScaleFactorTestValue = textScale;
      addTearDown(platformDispatcher.clearTextScaleFactorTestValue);
    }
  }
}
