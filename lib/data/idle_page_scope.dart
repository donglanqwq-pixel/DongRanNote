import 'dart:async';

final _permission = Object();
final _cachePressure = Object();

/// The permission is live, not a snapshot: a pointer or foreground repository
/// operation can revoke it while a digest or IDB request is pending.
Future<T> withIdlePagePriority<T>(
  Future<T> Function() action,
  bool Function() active, {
  bool Function()? stopPrefetch,
}) => runZoned(
  action,
  zoneValues: {_permission: active, _cachePressure: stopPrefetch},
);

/// A speculative scan may give up its remaining work instead of evicting
/// another cached page. Normal writes keep the cache's eviction policy.
bool stopPrefetchBeforeEviction() =>
    (Zone.current[_cachePressure] as bool Function()?)?.call() ?? false;

bool get inIdlePageWork => Zone.current[_permission] != null;
bool get mayContinueIdleWork =>
    (Zone.current[_permission] as bool Function()?)?.call() ?? true;

class IdlePageWorkCancelled implements Exception {
  const IdlePageWorkCancelled();
}
