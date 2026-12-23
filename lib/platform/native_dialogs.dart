import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// A handled null means the native dialog was cancelled or failed closed.
/// Only a missing/unavailable bridge permits presenting the Flutter fallback.
class NativeDialogReply {
  const NativeDialogReply(this.handled, [this.value]);
  final bool handled;
  final Object? value;
}

/// Real UIKit alerts in the iOS app, not Cupertino-painted Flutter widgets.
/// Web (including Safari on iPad) deliberately keeps the Flutter dialog.
class NativeDialogs {
  static const channel = MethodChannel('lightweight_notes/dialogs');

  static Future<NativeDialogReply> show({
    required String kind,
    required String title,
    required String action,
    required bool dark,
    String body = '',
    String value = '',
    String hint = '',
    bool destructive = false,
  }) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) {
      return const NativeDialogReply(false);
    }
    try {
      final result = await channel.invokeMethod<Object?>('show', {
        'kind': kind,
        'title': title,
        'body': body,
        'action': action,
        'cancel': '取消',
        'value': value,
        'hint': hint,
        'dark': dark,
        'destructive': destructive,
      });
      return NativeDialogReply(true, result);
    } on MissingPluginException {
      return const NativeDialogReply(false);
    } on PlatformException catch (error) {
      // Busy or interrupted native presentation is cancellation, never consent.
      // Do not create a second dialog when another native one may be visible.
      return NativeDialogReply(error.code != 'unavailable');
    }
  }
}
