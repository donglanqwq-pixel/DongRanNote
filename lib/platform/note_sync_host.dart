import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../data/library_repository.dart';
import 'close_guard.dart';
import 'note_sync_controller.dart';
import 'note_sync_controller_factory.dart';
import 'window_lifecycle.dart';

/// Shares the existing library owner with sync. Opening or repairing sync must
/// never delay access to the local library.
class NoteSyncHost extends StatefulWidget {
  const NoteSyncHost({
    super.key,
    required this.repository,
    required this.child,
    this.controllerFactory,
  });
  final LibraryRepository repository;
  final Widget child;
  final NoteSyncController Function(LibraryRepository)? controllerFactory;

  @override
  State<NoteSyncHost> createState() => _NoteSyncHostState();
}

class _NoteSyncHostState extends State<NoteSyncHost>
    with WidgetsBindingObserver {
  late final NoteSyncController _controller;
  bool _suspended = false;

  @override
  void initState() {
    super.initState();
    _controller = (widget.controllerFactory ?? createNoteSyncController)(
      widget.repository,
    );
    WidgetsBinding.instance.addObserver(this);
    installWindowCloseHandler(
      prepareToClose: () async {
        await appCloseGuards.prepareToClose();
        await widget.repository.flushOrThrow();
        return true;
      },
      closeSync: _controller.close,
      hasPendingChanges: () =>
          widget.repository.isSaving ||
          widget.repository.hasUnsavedChanges ||
          appCloseGuards.hasPendingChanges,
    );
    unawaited(
      _controller.initialize().catchError((Object _) {
        // The controller exposes the failure through the settings entry.
      }),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!kIsWeb &&
        defaultTargetPlatform == TargetPlatform.iOS &&
        (state == AppLifecycleState.paused ||
            state == AppLifecycleState.hidden)) {
      _suspended = true;
    }
    if (state == AppLifecycleState.resumed) {
      final afterSuspension = _suspended;
      _suspended = false;
      unawaited(
        () async {
          await _controller.foregroundExecutionOpportunity(
            afterSuspension: afterSuspension,
          );
        }().catchError((Object _) {
          // Retain the original installation and surface its current failure.
        }),
      );
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(
      _controller.close().then(
        (_) => _controller.dispose(),
        onError: (Object error, StackTrace stack) {
          // Keep the owner alive if native work could not be drained.
        },
      ),
    );
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      NoteSyncScope(controller: _controller, child: widget.child);
}
