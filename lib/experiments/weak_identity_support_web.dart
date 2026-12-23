import 'dart:js_interop';

@JS('globalThis.WeakRef')
external JSAny? get _weakRefConstructor;

/// Dart's JS runtime otherwise substitutes a strong LeakRef polyfill. Disable
/// cross-commit identity caching rather than retain deleted objects on that path.
bool get weakIdentityCacheSupported {
  final constructor = _weakRefConstructor;
  return constructor != null && constructor.isA<JSFunction>();
}
