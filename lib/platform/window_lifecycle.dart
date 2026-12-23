export 'window_lifecycle_stub.dart'
    if (dart.library.io) 'window_lifecycle_io.dart'
    if (dart.library.js_interop) 'window_lifecycle_web.dart';
