import 'dart:async';

typedef CloseGuard = FutureOr<void> Function();

/// Routes can finish their active interaction before the desktop window closes.
/// A rejected guard leaves the application open so the user can retry saving.
class CloseGuardRegistry {
  final Set<CloseGuard> _guards = {};
  final Map<CloseGuard, bool Function()> _pendingChecks = {};

  /// Browsers cannot await [prepareToClose] when unloading a tab. This
  /// synchronous view lets the host request a confirmation for live work.
  bool get hasPendingChanges => _pendingChecks.values.any((check) => check());

  void Function() add(CloseGuard guard, {bool Function()? hasPendingChanges}) {
    _guards.add(guard);
    if (hasPendingChanges != null) _pendingChecks[guard] = hasPendingChanges;
    return () {
      _guards.remove(guard);
      _pendingChecks.remove(guard);
    };
  }

  Future<void> prepareToClose() async {
    for (final guard in _guards.toList()) {
      if (_guards.contains(guard)) await guard();
    }
  }
}

final appCloseGuards = CloseGuardRegistry();
