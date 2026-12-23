import 'package:flutter/foundation.dart';

/// Defaults apply only to missing preferences. Explicit user choices, including
/// false, always win. Reading an older catalog never rewrites its settings.
const featureDefaults = <String, bool>{
  'twoFingerUndo': true,
  'threeFingerRedo': true,
  'pencilDoubleTap': true,
  'shapeAssist': true,
  'objectSnap': true,
  'angleSnap': true,
  'compactToolbar': true,
  'gestureAuditEnabled': true,
  'adaptiveEraser': true,
  // User-requested default-on candidate. The model remains synthetic-only;
  // this preference is not a claim of human handwriting or release validation.
  'smartErase': true,
};

bool featureEnabled(Map<String, dynamic> settings, String key) {
  if (key == 'gestureAuditEnabled' && kReleaseMode) return false;
  if (settings.containsKey(key)) return settings[key] == true;
  return featureDefaults[key] ?? false;
}
