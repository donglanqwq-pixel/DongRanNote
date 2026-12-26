import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../data/library_repository.dart';
import 'close_guard.dart';
import 'note_sync_controller.dart';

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
        !widget.repository.hasIdleWork) {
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
    // The cold publication and backup prewarm would otherwise decode the
    // same pages concurrently. A queued transfer or offline peer is not work
    // on the local library and must not prevent maintenance.
    final sync = context.getInheritedWidgetOfExactType<NoteSyncScope>()?.notifier;
    bool preparing() =>
        sync != null &&
        (sync.loading || (sync.preparingChanges && sync.failure == null));
    if (appCloseGuards.hasPendingChanges ||
        widget.repository.isSaving ||
        preparing()) {
      lastInput = elapsed.elapsed;
      _wake();
      return;
    }
    final ticket = generation;
    running = true;
    try {
      await widget.repository.prepareIdleStep(
        () => mounted && foreground && generation == ticket && !preparing(),
      );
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
