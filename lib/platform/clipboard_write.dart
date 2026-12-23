export 'clipboard_write_stub.dart'
    if (dart.library.io) 'clipboard_write_native.dart'
    if (dart.library.js_interop) 'clipboard_write_web.dart';
