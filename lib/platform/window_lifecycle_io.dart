import 'dart:io';

import 'package:flutter/services.dart';

void installWindowCloseHandler({
  required Future<bool> Function() prepareToClose,
  required Future<void> Function() closeSync,
  required bool Function() hasPendingChanges,
}) {
  if (!Platform.isWindows) return;
  const channel = MethodChannel('lightweight_notes/window');
  channel.setMethodCallHandler((call) async {
    // Only the native owner knows whether this save attempt is still current.
    // A late save response must never shut down a window that stayed open.
    if (call.method == 'closeSync') {
      try {
        await closeSync();
        return true;
      } catch (_) {
        return false;
      }
    }
    if (call.method != 'prepareToClose') throw MissingPluginException();
    try {
      return await prepareToClose();
    } catch (_) {
      return false;
    }
  });
  channel.invokeMethod<void>('ready').catchError((Object _) {});
}

void removeStartupLoading() {}
void synchronizeWindowTheme(bool dark) {}
void showStartupLoadingFailure(String message) {}
