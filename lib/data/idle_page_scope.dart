import 'dart:async';

final _permission = Object();

/// The permission is live, not a snapshot: a pointer or foreground repository
/// operation can revoke it while a digest or IDB request is pending.
Future<T> withIdlePagePriority<T>(
  Future<T> Function() action,
  bool Function() active,
) => runZoned(action, zoneValues: {_permission: active});

bool get inIdlePageWork => Zone.current[_permission] != null;
bool get mayContinueIdleWork =>
    (Zone.current[_permission] as bool Function()?)?.call() ?? true;

class IdlePageWorkCancelled implements Exception {
  const IdlePageWorkCancelled();
}
