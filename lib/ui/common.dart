import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../platform/native_dialogs.dart';
import 'menu_motion.dart';
import 'note_dialog.dart';
import 'note_dialog_route.dart';
import 'toolbar_popover.dart';
import 'note_menu.dart'
    show
        NoteGlassSurface,
        noteDestructiveButtonStyleFor,
        noteDestructiveColorFor;
import 'toolbar_metrics.dart';
import 'toolbar_hold.dart';

const inkColor = Color(0xff29282d);
const accentColor = Color(0xff59545e);
const warmPaper = Color(0xfff7f5ef);

/// Shared bubble content for both scaffold notifications and modal workspaces.
class NoteNotice extends StatelessWidget {
  const NoteNotice(this.message, {super.key});
  final String message;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final media = MediaQuery.of(context);
      final width = _noticeWidth(context, message, bounds.maxWidth);
      return SizedBox(
        width: width,
        child: NoteGlassSurface(
          key: const ValueKey('note-notice-surface'),
          radius: 14,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: math.max(
                1,
                math.min(
                  240,
                  math.min(
                    bounds.maxHeight,
                    media.size.height -
                        media.padding.vertical -
                        media.viewInsets.vertical -
                        32,
                  ),
                ),
              ),
            ),
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Text(
                message,
                style: Theme.of(context).textTheme.bodyMedium!
                    .copyWith(color: NoteGlassSurface.foregroundOf(context)),
              ),
            ),
          ),
        ),
      );
    },
  );
}

double _noticeWidth(BuildContext context, String message, double maxWidth) {
  final media = MediaQuery.of(context);
  final available = math.max(
    1.0,
    math.min(
      maxWidth,
      media.size.width -
          media.padding.horizontal -
          media.viewInsets.horizontal -
          32,
    ),
  );
  final measure = TextPainter(
    text: TextSpan(
      text: message,
      style: Theme.of(context).textTheme.bodyMedium!
          .copyWith(color: NoteGlassSurface.foregroundOf(context)),
    ),
    textDirection: Directionality.of(context),
    textScaler: media.textScaler,
  )..layout(maxWidth: math.max(1, available - 28));
  final width = math.min(available, math.max(100.0, measure.width + 28));
  measure.dispose();
  return width;
}

void showNotice(
  BuildContext context,
  String message, {
  Rect? avoid,
  Rect? region,
}) {
  if (!context.mounted) return;
  if (ModalRoute.of(context)?.opaque == false) {
    _showDialogNotice(context, message, avoid: avoid, region: region);
    return;
  }
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      behavior: SnackBarBehavior.floating,
      width: _noticeWidth(context, message, double.infinity),
      backgroundColor: Colors.transparent,
      elevation: 0,
      padding: EdgeInsets.zero,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      content: NoteNotice(message),
    ),
    snackBarAnimationStyle: noteMenuAnimationStyle(context),
  );
}

// A scaffold snackbar is painted below a dialog route. Use the same bubble
// above that route, with whole-window bounds instead of a small preview viewport.
final _dialogNotices = Expando<VoidCallback>();

void _showDialogNotice(
  BuildContext context,
  String message, {
  Rect? avoid,
  Rect? region,
}) {
  final overlay = Overlay.of(context, rootOverlay: true);
  _dialogNotices[overlay]?.call();
  late OverlayEntry entry;
  var removed = false;
  void remove() {
    if (removed) return;
    removed = true;
    _dialogNotices[overlay] = null;
    entry.remove();
    entry.dispose();
  }

  final content = InheritedTheme.captureAll(
    context,
    _DialogNotice(
      message: message,
      onDismiss: remove,
      avoid: avoid,
      region: region,
    ),
  );
  entry = OverlayEntry(builder: (_) => content);
  _dialogNotices[overlay] = remove;
  overlay.insert(entry);
}

class _DialogNotice extends StatefulWidget {
  const _DialogNotice({
    required this.message,
    required this.onDismiss,
    this.avoid,
    this.region,
  });
  final String message;
  final VoidCallback onDismiss;
  final Rect? avoid, region;
  @override
  State<_DialogNotice> createState() => _DialogNoticeState();
}

class _DialogNoticeState extends State<_DialogNotice>
    with SingleTickerProviderStateMixin {
  late final _fade = AnimationController(
    vsync: this,
    animationBehavior: AnimationBehavior.preserve,
  );
  late final _opacity = CurvedAnimation(
    parent: _fade,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInCubic,
  );
  Timer? _timer;
  bool _started = false;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final motion = noteMenuAnimationStyle(context);
    _fade.duration = motion.duration ?? Duration.zero;
    _fade.reverseDuration = motion.reverseDuration ?? Duration.zero;
    if (!_started) {
      _started = true;
      _fade.forward();
      _timer = Timer(const Duration(seconds: 4), () async {
        await _fade.reverse();
        if (mounted) widget.onDismiss();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final bubble = FadeTransition(
      opacity: _opacity,
      child: Semantics(liveRegion: true, child: NoteNotice(widget.message)),
    );
    if (widget.region case final Rect region) {
      // Dialog padding may already have consumed MediaQuery.padding. Clamp in
      // the root overlay, whose safe area still describes the actual window.
      final media = MediaQuery.of(context);
      final safe = Rect.fromLTRB(
        math.max(16, media.padding.left),
        math.max(16, media.padding.top),
        media.size.width - math.max(16, media.padding.right),
        media.size.height -
            math.max(
              16,
              math.max(media.padding.bottom, media.viewInsets.bottom),
            ),
      );
      return Positioned.fromRect(
        rect: region.intersect(safe),
        child: Align(alignment: Alignment.topLeft, child: bubble),
      );
    }
    return Positioned.fill(
      child: Padding(
        padding: EdgeInsets.only(
          bottom: math.max(
            MediaQuery.viewInsetsOf(context).bottom,
            widget.avoid == null
                ? 0
                : math.max(
                    0,
                    MediaQuery.sizeOf(context).height - widget.avoid!.top + 8,
                  ),
          ),
        ),
        child: SafeArea(
          minimum: const EdgeInsets.all(16),
          child: Align(alignment: Alignment.bottomCenter, child: bubble),
        ),
      ),
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    _opacity.dispose();
    _fade.dispose();
    super.dispose();
  }
}

Future<T?> guarded<T>(BuildContext context, Future<T> Function() task) async {
  try {
    return await task();
  } catch (error) {
    if (context.mounted) showNotice(context, '操作未完成：$error');
    return null;
  }
}

Future<String?> requestText(
  BuildContext context,
  String title, {
  String value = '',
  String hint = '',
  bool multiline = false,
  Rect? anchor,
  Rect? toolbar,
  Axis axis = Axis.horizontal,
}) async {
  if (!context.mounted) return null;
  final origin = ModalRoute.of(context);
  if (origin != null && !origin.isCurrent) return null;
  if (!multiline && anchor == null) {
    final reply = await NativeDialogs.show(
      kind: 'text',
      title: title,
      action: '确定',
      dark: Theme.of(context).brightness == Brightness.dark,
      value: value,
      hint: hint,
    );
    if (!context.mounted || (origin != null && !origin.isCurrent)) return null;
    if (reply.handled) {
      final text = reply.value is String ? (reply.value as String).trim() : '';
      return text.isEmpty ? null : text;
    }
  }
  final controller = TextEditingController(text: value);
  final result = await showNoteDialog<String>(
    context: context,
    anchor: anchor,
    toolbar: toolbar,
    axis: axis,
    builder: (context) => NoteDialog(
      title: title,
      content: TextField(
        controller: controller,
        autofocus: true,
        minLines: multiline ? 4 : 1,
        maxLines: multiline ? 12 : 1,
        decoration: InputDecoration(hintText: hint),
        onSubmitted: multiline
            ? null
            : (v) {
                if (v.trim().isNotEmpty) closeToolbarPopover(context, v.trim());
              },
      ),
      actions: [
        TextButton(
          onPressed: () => closeToolbarPopover(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () {
            if (controller.text.trim().isNotEmpty) {
              closeToolbarPopover(context, controller.text.trim());
            }
          },
          child: const Text('确定'),
        ),
      ],
    ),
  );
  controller.dispose();
  return context.mounted && (origin == null || origin.isCurrent)
      ? result
      : null;
}

Future<bool> confirmAction(
  BuildContext context,
  String title,
  String body, {
  String action = '确定',
  bool destructive = false,
}) async {
  if (!context.mounted) return false;
  final origin = ModalRoute.of(context);
  if (origin != null && !origin.isCurrent) return false;
  final reply = await NativeDialogs.show(
    kind: 'confirm',
    title: title,
    body: body,
    action: action,
    destructive: destructive,
    dark: Theme.of(context).brightness == Brightness.dark,
  );
  if (!context.mounted || (origin != null && !origin.isCurrent)) return false;
  if (reply.handled) return reply.value == true;
  final result =
      await showNoteDialog<bool>(
        context: context,
        builder: (context) => NoteDialog(
          title: title,
          content: Text(body),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              style: destructive
                  ? noteDestructiveButtonStyleFor(context).copyWith(
                      backgroundColor: WidgetStatePropertyAll(
                        noteDestructiveColorFor(context).withValues(alpha: .14),
                      ),
                    )
                  : null,
              onPressed: () => Navigator.pop(context, true),
              child: Text(action),
            ),
          ],
        ),
      ) ??
      false;
  return context.mounted && (origin == null || origin.isCurrent) && result;
}

class ToolButton extends StatefulWidget {
  const ToolButton({
    super.key,
    required this.icon,
    required this.label,
    this.onPressed,
    this.onLongPress,
    this.propertiesActive = false,
    this.selected = false,
    this.compact = false,
    this.destructive = false,
  });
  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final VoidCallback? onLongPress;
  final bool selected, compact;
  final bool destructive;
  final bool propertiesActive;
  @override
  State<ToolButton> createState() => _ToolButtonState();
}

class _ToolButtonState extends State<ToolButton> {
  bool pressed = false;

  void _release() {
    if (mounted && pressed) setState(() => pressed = false);
  }

  @override
  Widget build(BuildContext context) {
    final host = ToolbarPopoverHost.maybeOf(context);
    final localHighlight = host?.paintSourceHighlight != false;
    // A live shared connector owns its circle. Starting an InkHighlight even
    // one frame before switching leaves its fading circle under the new pin.
    final localInk = host?.drawsSourceFeedback != true;
    final foreground = NoteGlassSurface.foregroundOf(context);
    final accent = NoteGlassSurface.accentOf(context);
    final destructive = noteDestructiveColorFor(context);
    return Listener(
      onPointerDown: (_) {
        if (widget.onPressed != null || widget.onLongPress != null) {
          setState(() => pressed = true);
        }
      },
      onPointerUp: (_) => _release(),
      onPointerCancel: (_) => _release(),
      child: AnimatedScale(
        scale: pressed && !widget.propertiesActive && localHighlight ? .88 : 1,
        duration: widget.propertiesActive
            ? Duration.zero
            : const Duration(milliseconds: 100),
        child: ToolbarHold(
          onMenu: widget.onPressed == null ? null : widget.onLongPress,
          child: IconButton(
            // Keep the accessible name on the button itself. An outer Tooltip
            // becomes a separate group in Flutter Web's semantics tree.
            tooltip: widget.label,
            style: IconButton.styleFrom(
              foregroundColor: widget.propertiesActive
                  ? accent
                  : widget.destructive
                  ? destructive
                  : foreground,
              backgroundColor: widget.propertiesActive
                  ? accent.withValues(alpha: .16)
                  : widget.selected
                  ? foreground.withValues(alpha: .14)
                  : Colors.transparent,
              disabledForegroundColor: widget.destructive
                  ? destructive.withValues(alpha: .38)
                  : foreground.withValues(alpha: .28),
              hoverColor: localInk
                  ? foreground.withValues(alpha: .10)
                  : Colors.transparent,
              highlightColor: localInk
                  ? foreground.withValues(alpha: .14)
                  : Colors.transparent,
              minimumSize: const Size.square(toolbarHighlightDiameter),
              maximumSize: const Size.square(toolbarHighlightDiameter),
              tapTargetSize: MaterialTapTargetSize.padded,
              shape: const CircleBorder(),
              padding: const EdgeInsets.all(6),
            ),
            onPressed: widget.onPressed,
            icon: Icon(widget.icon, size: 20),
          ),
        ),
      ),
    );
  }
}

String dateLabel(DateTime date) {
  final local = date.toLocal();
  return '${local.year}.${local.month.toString().padLeft(2, '0')}.${local.day.toString().padLeft(2, '0')}';
}
