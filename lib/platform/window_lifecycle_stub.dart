void installWindowCloseHandler({
  required Future<bool> Function() prepareToClose,
  required bool Function() hasPendingChanges,
}) {}

void removeStartupLoading() {}
void synchronizeWindowTheme(bool dark) {}

void showStartupLoadingFailure(String message) {}
