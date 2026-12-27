import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../data/idle_page_scope.dart';
import '../data/library_repository.dart';
import 'note_storage.dart';
import 'close_guard.dart';

/// Runs a single disposable cache task between quiet periods. Never adds a
/// timer to an active stroke or starts work in a hidden/background window.
class IdleLibraryMaintenance extends StatefulWidget {
  const IdleLibraryMaintenance({
    super.key,
    required this.repository,
    required this.child,
  });
  final LibraryRepository repository;
  final Widget child;
  @override
  State<IdleLibraryMaintenance> createState() => _IdleLibraryMaintenanceState();
}

class _IdleLibraryMaintenanceState extends State<IdleLibraryMaintenance>
    with WidgetsBindingObserver {
  static const quiet = Duration(seconds: 5);
  static const betweenJobs = Duration(milliseconds: 32);
  final elapsed = GestureBinding.instance.samplingClock.stopwatch()..start();
  final held = <int>{};
  Timer? timer;
  bool foreground = true, running = false;
  int generation = 0;
  Duration lastInput = Duration.zero;
  Duration storageCheckAfter = Duration.zero;

  // Reuse an idle opportunity following normal activity. No polling timer.
  bool get storageDue =>
      elapsed.elapsed >= storageCheckAfter &&
      canInspectNoteStorage(widget.repository);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    foreground =
        WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    GestureBinding.instance.pointerRouter.addGlobalRoute(_pointer);
    HardwareKeyboard.instance.addHandler(_key);
    widget.repository.addListener(_wake);
    _wake();
  }

  void _wake() {
    if (!mounted ||
        !foreground ||
        held.isNotEmpty ||
        running ||
        timer != null ||
        (!widget.repository.hasIdleWork && !storageDue)) {
      return;
    }
    final remaining = quiet - (elapsed.elapsed - lastInput);
    timer = Timer(remaining > Duration.zero ? remaining : betweenJobs, _run);
  }

  void _activity() {
    generation++;
    lastInput = elapsed.elapsed;
    _wake();
  }

  void _pointer(PointerEvent e) {
    if (e is PointerDownEvent) {
      held.add(e.pointer);
      timer?.cancel();
      timer = null;
      _activity();
    } else if (e is PointerUpEvent || e is PointerCancelEvent) {
      held.remove(e.pointer);
      _activity();
    } else if (held.isEmpty &&
        (e is PointerHoverEvent ||
            e is PointerSignalEvent ||
            e is PointerPanZoomUpdateEvent)) {
      _activity();
    }
  }

  bool _key(KeyEvent event) {
    _activity();
    return false;
  }

  Future<void> _run() async {
    timer = null;
    if (!mounted || !foreground || held.isNotEmpty) return;
    if (elapsed.elapsed - lastInput < quiet) {
      _wake();
      return;
    }
    if (appCloseGuards.hasPendingChanges || widget.repository.isSaving) {
      lastInput = elapsed.elapsed;
      _wake();
      return;
    }
    final ticket = generation;
    bool stillIdle() => mounted && foreground && generation == ticket;
    running = true;
    try {
      if (widget.repository.hasIdleWork) {
        await widget.repository.prepareIdleStep(stillIdle);
      } else if (storageDue) {
        storageCheckAfter = elapsed.elapsed + const Duration(minutes: 5);
        try {
          await withIdlePagePriority(
            () => cleanNoteStorage(widget.repository, automatic: true),
            () => stillIdle() && !widget.repository.isSaving,
          );
        } on Exception {
          // Maintenance is optional. The next quiet opportunity can retry.
        }
      }
    } finally {
      running = false;
      _wake();
    }
  }

  @override
  void didUpdateWidget(IdleLibraryMaintenance oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.repository == widget.repository) return;
    generation++;
    storageCheckAfter = Duration.zero;
    oldWidget.repository.removeListener(_wake);
    widget.repository.addListener(_wake);
    _activity();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    foreground = state == AppLifecycleState.resumed;
    generation++;
    timer?.cancel();
    timer = null;
    held.clear();
    lastInput = elapsed.elapsed;
    _wake();
  }

  @override
  void dispose() {
    generation++;
    foreground = false;
    timer?.cancel();
    widget.repository.removeListener(_wake);
    HardwareKeyboard.instance.removeHandler(_key);
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_pointer);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
