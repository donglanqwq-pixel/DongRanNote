import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import '../platform/note_sync_controller.dart';
import 'common.dart' show showNotice;
import 'note_file_send_dialog.dart';
import 'note_dialog.dart';
import 'menu_motion.dart';
import 'note_dialog_route.dart';
import 'note_file_share.dart';
import 'note_menu.dart' show NoteGlassSurface;
import 'toolbar_popover.dart';
import 'toolbar_metrics.dart';

@immutable
class PreparedNoteFile {
  const PreparedNoteFile({
    required this.bytes,
    required this.filename,
    required this.mimeType,
  });

  final Uint8List bytes;
  final String filename;
  final String mimeType;
}

/// Keeps the actual share button alive until the native sheet returns.
class FileDeliveryActions extends StatefulWidget {
  const FileDeliveryActions({
    super.key,
    required this.prepare,
    this.onBusyChanged,
    this.onDelivered,
    this.shareClient,
    this.iconsOnly = false,
    this.onCopy,
    this.onSubmitted,
    this.onShareHandoff,
  });

  final Future<PreparedNoteFile?> Function(bool share) prepare;
  final ValueChanged<bool>? onBusyChanged;
  final void Function(bool share)? onDelivered;
  final SharePlus? shareClient;
  final bool iconsOnly;
  final Future<void> Function()? onCopy;

  /// The SDK has durably accepted the original request, not delivered it yet.
  final VoidCallback? onSubmitted;

  /// Native sharing opened successfully. Some platforms cannot report whether
  /// another app ultimately received it; this is separate from [onDelivered].
  final VoidCallback? onShareHandoff;

  @override
  State<FileDeliveryActions> createState() => _FileDeliveryActionsState();
}

class _FileDeliveryActionsState extends State<FileDeliveryActions> {
  bool _busy = false;
  bool _sharing = false;
  bool _deviceDialog = false;
  bool _choosingShare = false;
  bool _copying = false;
  String? _error;

  Future<void> _deliver(bool share, BuildContext buttonContext) async {
    if (_busy) return;
    final session = buttonContext
        .getInheritedWidgetOfExactType<ToolbarPopoverScope>()
        ?.session;
    final route = ModalRoute.of(buttonContext);
    bool sourceIsActive() =>
        mounted &&
        buttonContext.mounted &&
        session?.isOpen != false &&
        route?.isCurrent != false &&
        route?.isActive != false;
    setState(() {
      _busy = true;
      _sharing = share;
      _error = null;
    });
    final onBusyChanged = widget.onBusyChanged;
    onBusyChanged?.call(true);
    try {
      final file = await widget.prepare(share);
      if (!sourceIsActive() || file == null) return;
      final bool delivered;
      if (share) {
        // Flush layout changes made while preparing (rotation, toolbar drag,
        // validation rows) before UIKit receives the source rectangle.
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted || !buttonContext.mounted || !sourceIsActive()) return;
        // Measure only now: generation may have moved the live button.
        final result = await shareNoteFile(
          buttonContext,
          bytes: file.bytes,
          filename: file.filename,
          mimeType: file.mimeType,
          shareClient: widget.shareClient,
        );
        delivered = result?.status == ShareResultStatus.success;
        if (mounted &&
            result != null &&
            result.status != ShareResultStatus.dismissed) {
          widget.onShareHandoff?.call();
        }
      } else {
        final path = await FilePicker.platform.saveFile(
          fileName: file.filename,
          bytes: file.bytes,
        );
        delivered = path?.isNotEmpty == true;
      }
      if (mounted && sourceIsActive() && delivered) {
        // Callers with a delivery callback own completion feedback (for
        // example, screenshots close their capture surface).
        if (!share && widget.onDelivered == null) showNotice(context, '已保存');
        widget.onDelivered?.call(share);
      }
    } catch (error) {
      if (sourceIsActive()) {
        final reason = error is FormatException
            ? error.message
            : error.toString();
        setState(
          () => _error = error is FormatException
              ? reason
              : '${share ? '分享' : '保存'}失败：$reason。请重试。',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
      onBusyChanged?.call(false);
    }
  }

  Future<void> _sendToDevice(NoteSyncController controller) async {
    if (_busy ||
        _deviceDialog ||
        !controller.registered ||
        !controller.supportsFileDelivery) {
      return;
    }
    final route = ModalRoute.of(context);
    final session = context
        .getInheritedWidgetOfExactType<ToolbarPopoverScope>()
        ?.session;
    // A child modal covers this route, but does not deactivate its source.
    bool sourceIsActive() =>
        mounted &&
        controller.registered &&
        controller.supportsFileDelivery &&
        route?.isActive != false &&
        session?.isOpen != false;
    setState(() => _deviceDialog = true);
    try {
      final submitted = await showNoteDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) => NoteFileSendDialog(
          controller: controller,
          prepare: () => widget.prepare(true),
          sourceIsActive: sourceIsActive,
          closeOnSubmitted: widget.onSubmitted != null,
        ),
      );
      if (mounted && submitted == true) widget.onSubmitted?.call();
    } finally {
      if (mounted) setState(() => _deviceDialog = false);
    }
  }

  Future<void> _copy() async {
    if (_busy || _deviceDialog || _choosingShare || widget.onCopy == null) {
      return;
    }
    setState(() {
      _busy = true;
      _copying = true;
      _error = null;
    });
    final onBusyChanged = widget.onBusyChanged;
    onBusyChanged?.call(true);
    try {
      await widget.onCopy!();
    } catch (error) {
      if (mounted) {
        setState(() => _error = '复制失败：$error。请重试。');
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _copying = false;
        });
      }
      onBusyChanged?.call(false);
    }
  }

  Future<void> _chooseShare(
    BuildContext buttonContext,
    NoteSyncController? controller,
  ) async {
    if (_busy || _deviceDialog || _choosingShare) return;
    if (controller == null ||
        !controller.registered ||
        !controller.supportsFileDelivery) {
      return _deliver(true, buttonContext);
    }
    setState(() => _choosingShare = true);
    bool? systemShare;
    try {
      final box = buttonContext.findRenderObject()! as RenderBox;
      final source = ModalRoute.of(buttonContext);
      systemShare = await showToolbarPopover<bool>(
        context: buttonContext,
        anchor: MatrixUtils.transformRect(
          box.getTransformTo(null),
          Rect.fromCenter(
            center: box.size.center(Offset.zero),
            width: toolbarHighlightDiameter,
            height: toolbarHighlightDiameter,
          ),
        ),
        semanticLabel: '分享',
        builder: (_) => NoteFileShareMenu(
          controller: controller,
          prepare: () => widget.prepare(true),
          sourceIsActive: () =>
              mounted &&
              buttonContext.mounted &&
              source?.isActive != false &&
              controller.registered &&
              controller.supportsFileDelivery,
        ),
      );
    } finally {
      if (mounted) setState(() => _choosingShare = false);
    }
    if (!mounted || !buttonContext.mounted || systemShare == null) return;
    if (systemShare) {
      await _deliver(true, buttonContext);
    } else {
      widget.onSubmitted?.call();
    }
  }

  Widget _compactActions(NoteSyncController? controller) {
    final disabled = _busy || _deviceDialog || _choosingShare;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        Builder(
          builder: (buttonContext) => IconButton(
            tooltip: '分享',
            style: ButtonStyle(
              minimumSize: const WidgetStatePropertyAll(Size.square(44)),
              maximumSize: const WidgetStatePropertyAll(Size.square(44)),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              alignment: Alignment.center,
              padding: const WidgetStatePropertyAll(EdgeInsets.zero),
              overlayColor: const WidgetStatePropertyAll(Colors.transparent),
              backgroundColor: const WidgetStatePropertyAll(Colors.transparent),
              foregroundColor: WidgetStateProperty.resolveWith((states) {
                final foreground = NoteGlassSurface.foregroundOf(buttonContext);
                if (_choosingShare ||
                    states.contains(WidgetState.hovered) ||
                    states.contains(WidgetState.pressed) ||
                    states.contains(WidgetState.focused)) {
                  return NoteGlassSurface.accentForegroundOf(buttonContext);
                }
                return states.contains(WidgetState.disabled)
                    ? foreground.withValues(alpha: .38)
                    : foreground;
              }),
              foregroundBuilder: (_, states, child) => Center(
                child: Container(
                  width: toolbarHighlightDiameter,
                  height: toolbarHighlightDiameter,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border:
                        states.contains(WidgetState.focused) && !_choosingShare
                        ? Border.all(
                            color: NoteGlassSurface.accentForegroundOf(
                              buttonContext,
                            ),
                          )
                        : null,
                  ),
                  child: child,
                ),
              ),
            ),
            onPressed: disabled
                ? null
                : () => _chooseShare(buttonContext, controller),
            icon: _actionIcon(buttonContext, share: true),
          ),
        ),
        if (widget.onCopy != null)
          IconButton(
            tooltip: '复制',
            onPressed: disabled ? null : _copy,
            icon: _copying
                ? const SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(LucideIcons.copy, size: 20),
          ),
        Builder(
          builder: (buttonContext) => IconButton(
            tooltip: '保存文件',
            onPressed: disabled ? null : () => _deliver(false, buttonContext),
            icon: _actionIcon(buttonContext, share: false),
          ),
        ),
      ],
    );
  }

  Widget _actionIcon(BuildContext context, {required bool share}) {
    final motion = noteMenuAnimationStyle(context);
    final active = _busy && !_copying && _sharing == share;
    return SizedBox.square(
      dimension: widget.iconsOnly ? 20 : 18,
      child: NoteContentTransition(
        duration: motion.duration ?? Duration.zero,
        curve: motion.curve ?? Curves.linear,
        child: active
            ? CircularProgressIndicator(
                key: const ValueKey('file-delivery-progress'),
                strokeWidth: 2,
              )
            : Icon(
                share ? LucideIcons.share2 : LucideIcons.download,
                key: ValueKey(share),
                size: widget.iconsOnly ? 20 : 18,
              ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final controller = NoteSyncScope.maybeOf(context);
    final deviceEnabled =
        controller?.registered == true &&
        controller?.supportsFileDelivery == true;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        NotePresence(
          visible: _error != null,
          axis: Axis.vertical,
          alignment: Alignment.topLeft,
          child: Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              _error ?? '',
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        ),
        if (widget.iconsOnly)
          _compactActions(controller)
        else
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 0,
            runSpacing: 8,
            children: [
              Builder(
                builder: (buttonContext) => FilledButton.icon(
                  onPressed: _busy || _deviceDialog
                      ? null
                      : () => _deliver(true, buttonContext),
                  icon: _actionIcon(buttonContext, share: true),
                  label: const Text('分享'),
                ),
              ),
              Builder(
                builder: (buttonContext) {
                  final foreground = NoteGlassSurface.foregroundOf(
                    buttonContext,
                  );
                  return Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: OutlinedButton.icon(
                      onPressed: _busy || _deviceDialog
                          ? null
                          : () => _deliver(false, buttonContext),
                      style: ButtonStyle(
                        foregroundColor: WidgetStateProperty.resolveWith(
                          (states) => states.contains(WidgetState.disabled)
                              ? foreground.withValues(alpha: .38)
                              : foreground,
                        ),
                        iconColor: WidgetStateProperty.resolveWith(
                          (states) => states.contains(WidgetState.disabled)
                              ? foreground.withValues(alpha: .38)
                              : foreground,
                        ),
                        side: WidgetStatePropertyAll(
                          BorderSide(color: foreground.withValues(alpha: .28)),
                        ),
                        overlayColor: WidgetStatePropertyAll(
                          foreground.withValues(alpha: .08),
                        ),
                      ),
                      icon: _actionIcon(buttonContext, share: false),
                      label: const Text('保存文件'),
                    ),
                  );
                },
              ),
              NotePresence(
                visible: deviceEnabled,
                axis: Axis.horizontal,
                alignment: Alignment.centerRight,
                child: Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: OutlinedButton.icon(
                    onPressed: !deviceEnabled || _busy || _deviceDialog
                        ? null
                        : () => _sendToDevice(controller!),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: NoteGlassSurface.foregroundOf(context),
                      side: BorderSide(
                        color: NoteGlassSurface.foregroundOf(context)
                            .withValues(alpha: .28),
                      ),
                    ),
                    icon: const Icon(LucideIcons.send, size: 18),
                    label: const Text('发送到设备'),
                  ),
                ),
              ),
            ],
          ),
      ],
    );
  }
}

Future<void> showFileDeliveryDialog(
  BuildContext context, {
  required String title,
  required Future<PreparedNoteFile?> Function(bool share) prepare,
  Rect? anchor,
  Rect? toolbar,
  Axis axis = Axis.horizontal,
  void Function(bool share)? onDelivered,
  SharePlus? shareClient,
}) async {
  await showNoteDialog<void>(
    context: context,
    anchor: anchor,
    toolbar: toolbar,
    axis: axis,
    builder: (_) => _FileDeliveryDialog(
      title: title,
      prepare: prepare,
      onDelivered: onDelivered,
      shareClient: shareClient,
    ),
  );
}

class _FileDeliveryDialog extends StatefulWidget {
  const _FileDeliveryDialog({
    required this.title,
    required this.prepare,
    this.onDelivered,
    this.shareClient,
  });
  final String title;
  final Future<PreparedNoteFile?> Function(bool share) prepare;
  final void Function(bool share)? onDelivered;
  final SharePlus? shareClient;

  @override
  State<_FileDeliveryDialog> createState() => _FileDeliveryDialogState();
}

class _FileDeliveryDialogState extends State<_FileDeliveryDialog> {
  bool _busy = false;

  @override
  Widget build(BuildContext context) => ToolbarPopoverBackScope(
    canPop: !_busy,
    child: NoteDialog(
      title: widget.title,
      content: FileDeliveryActions(
        prepare: widget.prepare,
        shareClient: widget.shareClient,
        onDelivered: widget.onDelivered,
        onBusyChanged: (busy) {
          if (mounted) setState(() => _busy = busy);
        },
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => closeToolbarPopover(context),
          child: const Text('关闭'),
        ),
      ],
    ),
  );
}
