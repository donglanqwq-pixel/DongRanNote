import 'dart:io';

import 'package:flutter/services.dart';

void installWindowCloseHandler({
  required Future<bool> Function() prepareToClose,
  required bool Function() hasPendingChanges,
}) {
  if (!Platform.isWindows) return;
  const channel = MethodChannel('lightweight_notes/window');
  channel.setMethodCallHandler((call) async {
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
