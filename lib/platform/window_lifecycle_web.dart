import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

/// This bridge exposes only a save barrier, never files, Node, or app data.
void installWindowCloseHandler({
  required Future<bool> Function() prepareToClose,
  required Future<void> Function() closeSync,
  required bool Function() hasPendingChanges,
}) {
  JSPromise<JSBoolean> prepare() => prepareToClose().then((ready) async {
    if (ready) await closeSync();
    return ready.toJS;
  }).toJS;
  web.window.setProperty('qingjianFlushBeforeClose'.toJS, prepare.toJS);
  web.window.addEventListener(
    'beforeunload',
    ((web.Event event) {
      // Browsers cannot wait for an asynchronous storage commit at unload.
      // Ask them to retain the page while an existing save is still pending.
      if (hasPendingChanges()) {
        event.preventDefault();
        (event as web.BeforeUnloadEvent).returnValue = 'unsaved';
      }
    }).toJS,
  );
}

void removeStartupLoading() {
  web.document.getElementById('loading')?.remove();
}

void synchronizeWindowTheme(bool dark) {
  final root = web.document.documentElement;
  final theme = dark ? 'dark' : 'light';
  if (root?.getAttribute('data-note-theme') != theme) {
    root?.setAttribute('data-note-theme', theme);
  }
}

@JS('noteStartupFailed')
external void _showStartupFailure(JSString message);

void showStartupLoadingFailure(String message) =>
    _showStartupFailure(message.toJS);
