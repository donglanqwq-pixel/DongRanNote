void installWindowCloseHandler({
  required Future<bool> Function() prepareToClose,
  required Future<void> Function() closeSync,
  required bool Function() hasPendingChanges,
}) {}

void removeStartupLoading() {}
void synchronizeWindowTheme(bool dark) {}

void showStartupLoadingFailure(String message) {}
