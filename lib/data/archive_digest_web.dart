import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

// Small entries cost less to hash inline than to cross the JS promise boundary.
const _nativeDigestMinBytes = 64 * 1024;

Future<String>? startArchiveDigest(Uint8List data) {
  if (data.length < _nativeDigestMinBytes ||
      !web.window.isSecureContext ||
      web.window.crypto.getProperty<JSAny?>('subtle'.toJS) == null ||
      web.window.crypto.subtle.getProperty<JSAny?>('digest'.toJS) == null) {
    return null;
  }
  return _digest(data);
}

Future<String> _digest(Uint8List data) async {
  final buffer = await web.window.crypto.subtle
      .digest('SHA-256'.toJS, data.toJS)
      .toDart;
  return (buffer as JSArrayBuffer).toDart
      .asUint8List()
      .map((b) => b.toRadixString(16).padLeft(2, '0'))
      .join();
}
