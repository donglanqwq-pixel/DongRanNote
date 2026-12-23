import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'menu_motion.dart';
import 'note_sync_status.dart';
import 'toolbar_popover.dart';

/// A modal step completes only after its outgoing surface has left the overlay.
/// Callers can then dispose their controllers or start the next step safely.
Future<T?> showNoteDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
  bool useSafeArea = true,
  Rect? anchor,
  Rect? toolbar,
  Axis axis = Axis.horizontal,
}) async {
  if (anchor != null) {
    return showToolbarPopover<T>(
      context: context,
      anchor: anchor,
      toolbar: toolbar,
      builder: builder,
      axis: axis,
    );
  }
  final navigator = Navigator.of(context, rootNavigator: true);
  final style = noteMenuAnimationStyle(context);
  final route = _NoteDialogRoute<T>(
    context: context,
    builder: (routeContext) => Shortcuts(
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.escape): DismissIntent(),
      },
      child: Actions(
        actions: {
          DismissIntent: CallbackAction<DismissIntent>(
            onInvoke: (_) {
              if (ModalRoute.of(routeContext)?.isCurrent == true) {
                unawaited(Navigator.of(routeContext).maybePop());
              }
              return null;
            },
          ),
        },
        child: Focus(autofocus: true, child: builder(routeContext)),
      ),
    ),
    themes: InheritedTheme.capture(from: context, to: navigator.context),
    barrierColor: DialogTheme.of(context).barrierColor ?? Colors.black54,
    barrierDismissible: barrierDismissible,
    useSafeArea: useSafeArea,
    traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop,
    style: style,
  );
  return NoteSyncStatusLayer.duringDialog(context, () async {
    final result = await navigator.push<T>(route);
    await route.completed;
    return result;
  });
}

class _NoteDialogRoute<T> extends DialogRoute<T> {
  _NoteDialogRoute({
    required super.context,
    required super.builder,
    required super.themes,
    required super.barrierColor,
    required super.barrierDismissible,
    required super.useSafeArea,
    required super.traversalEdgeBehavior,
    required AnimationStyle style,
  }) : _reverseDuration =
           style.reverseDuration ?? style.duration ?? Duration.zero,
       super(animationStyle: style);

  final Duration _reverseDuration;

  @override
  AnimationController createAnimationController() => AnimationController(
    vsync: navigator!,
    duration: transitionDuration,
    reverseDuration: reverseTransitionDuration,
    animationBehavior: AnimationBehavior.preserve,
  );

  @override
  Duration get reverseTransitionDuration => _reverseDuration;
}
