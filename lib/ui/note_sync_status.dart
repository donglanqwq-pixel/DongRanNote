import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../platform/note_sync_controller.dart';
import 'library_controls.dart';
import 'menu_motion.dart';
import 'note_menu.dart'
    show
        NoteGlassSurface,
        noteCommandMenuEntries,
        noteCommandMenuMinWidth,
        noteMenuRow;

String? _conditionLabel(NoteSyncController controller, NoteSyncDevice device) {
  return switch (controller.pendingConditionFor(device)) {
    NoteSyncQueueCondition.servicePaused => '对端暂停',
    NoteSyncQueueCondition.relayAvailable
        when controller.waitingSyncRelay != null &&
            controller.relayDestination?.target.route == device.route =>
      '可用中继',
    _ => null,
  };
}

/// The approval token alone does not mean the relay is available.
String noteSyncRelayStatus(NoteSyncController controller) {
  final target = controller.relayDestination?.target;
  return target == null
      ? '等待直连'
      : _conditionLabel(controller, target) ?? '等待直连';
}

/// A batch awaiting approval is not a claim about the remote installation.
String? noteSyncDeviceConnectionStatus(
  NoteSyncController controller,
  NoteSyncDevice device, {
  DateTime? now,
}) {
  final condition = _conditionLabel(controller, device);
  if (condition != null) return condition;
  final observation = controller.recentRouteFor(device);
  if (observation != null) {
    final age = (now ?? DateTime.now()).difference(observation.observedAt);
    if (!age.isNegative && age < noteSyncDirectEvidenceLifetime) {
      return switch (observation.kind) {
        NoteSyncRouteKind.direct => '刚刚直连',
        NoteSyncRouteKind.relay => '刚经中继',
        NoteSyncRouteKind.attachmentUnreachable => '附件未通',
        NoteSyncRouteKind.directAttemptFailed => '直连未通',
      };
    }
  }
  if (controller.waitingSyncRelay != null &&
      controller.relayDestination?.target.route == device.route) {
    return '等待直连';
  }
  return null;
}

// The dispatcher's recovery count covers the whole queue. It is neither a
// failed operation nor a reason to hide an actionable batch on another route.
_Part? _attention(NoteSyncController s) {
  if (s.failure != null) return (LucideIcons.circleAlert, '同步异常', null);
  if (s.conflictCount > 0) return (LucideIcons.gitMerge, '冲突', s.conflictCount);
  if (s.waitingSyncRelay != null) {
    return (LucideIcons.cloud, noteSyncRelayStatus(s), null);
  }
  if (s.waitingMobile) return (LucideIcons.pause, '手动同步', null);
  if (s.waitingNetwork) return (LucideIcons.wifiOff, '等待网络', null);
  if (s.waitingAuthorization > 0) return (LucideIcons.lock, '待授权', null);
  if (s.waitingRecovery > 0) {
    return (LucideIcons.history, '待恢复', s.waitingRecovery);
  }
  return null;
}

String noteSyncStatus(NoteSyncController controller) {
  if (controller.loading) return '加载中';
  if (controller.busy) return '同步中';
  if (!controller.registered && controller.failure == null) return '未配置';
  final reason = _attention(controller);
  if (reason != null) return _description(reason.$2, reason.$3);
  if (controller.pendingCount > 0) return '待发 ${controller.pendingCount}';
  if (controller.targets.isEmpty && controller.writableInstallations.isEmpty) {
    return '未选设备';
  }
  return '已就绪';
}

/// One event lifetime across routes. Only the library and the toolbar paint it.
class NoteSyncStatusLayer extends StatefulWidget {
  const NoteSyncStatusLayer({
    super.key,
    required this.child,
    required this.hidden,
  });
  final Widget child;
  final bool hidden;

  static Future<T> duringDialog<T>(
    BuildContext context,
    Future<T> Function() show,
  ) async {
    final layer = context.findAncestorStateOfType<_NoteSyncStatusLayerState>();
    if (layer == null) return show();
    layer.setDialogActive(true);
    try {
      return await show();
    } finally {
      if (layer.mounted) layer.setDialogActive(false);
    }
  }

  @override
  State<NoteSyncStatusLayer> createState() => _NoteSyncStatusLayerState();
}

class _NoteSyncStatusLayerState extends State<NoteSyncStatusLayer> {
  int _dialogs = 0;
  void setDialogActive(bool active) =>
      setState(() => _dialogs += active ? 1 : -1);

  Timer? _dismiss;
  int _completed = 0;
  bool _awaitingQuiet = false;
  (NoteSyncController, String?)? _identity;
  NoteSyncController? _sync;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final s = _sync = NoteSyncScope.maybeOf(context);
    final identity = s != null && s.registered ? (s, s.deviceId) : null;
    final completed = s == null ? 0 : s.sentCount + s.receivedCount;
    final changed = completed > _completed;
    _completed = completed;
    if (_identity != identity || s == null || !s.registered) {
      _identity = identity;
      _dismiss?.cancel();
      _dismiss = null;
      _awaitingQuiet = false;
      return;
    }
    if (s.pendingCount > 0 ||
        s.incomingCount > 0 ||
        s.receivingAttachments ||
        s.failure != null ||
        s.waitingRecovery > 0 ||
        s.conflictCount > 0) {
      _dismiss?.cancel();
      _dismiss = null;
      _awaitingQuiet = false;
      return;
    }
    if (s.preparingChanges) {
      _awaitingQuiet |= changed;
      _dismiss?.cancel();
      _dismiss = null;
      return;
    }
    if (!changed && !_awaitingQuiet) return;
    _awaitingQuiet = false;
    _dismiss?.cancel();
    _dismiss = Timer(const Duration(seconds: 2), () {
      setState(() => _dismiss = null);
    });
  }

  @override
  void dispose() {
    _dismiss?.cancel();
    super.dispose();
  }

  List<_Part> get parts {
    final s = _sync;
    if (s == null || !s.registered) return [];
    if (_dismiss != null) return [(LucideIcons.circleCheck, '已同步', null)];
    final outgoing = s.pendingCount;
    final incoming = s.incomingCount;
    final hasTraffic = outgoing > 0 || incoming > 0 || s.receivingAttachments;
    if (!hasTraffic &&
        s.failure == null &&
        s.conflictCount == 0 &&
        s.waitingRecovery == 0) {
      return [];
    }
    final targets = s.pendingTargets;
    final confirming =
        targets.isNotEmpty &&
        targets.every(
          (t) =>
              t.queuedCount == 0 && t.unknownCount == 0 && t.receivedCount > 0,
        );
    return [
      if (outgoing > 0)
        (
          confirming ? LucideIcons.clock : LucideIcons.arrowUp,
          confirming ? '待确认' : '待发',
          outgoing,
        ),
      if (incoming > 0)
        (LucideIcons.arrowDown, '接收', incoming)
      else if (s.receivingAttachments)
        (LucideIcons.arrowDown, '接收附件', null),
      ?_attention(s),
    ];
  }

  @override
  Widget build(BuildContext context) => _SyncReadout(
    items: parts,
    hidden: widget.hidden || _dialogs > 0,
    child: widget.child,
  );
}

typedef _Part = (IconData, String, int?);

String _description(String label, int? count) =>
    count == null ? label : '$label $count';

class _SyncReadout extends InheritedWidget {
  const _SyncReadout({
    required this.items,
    required this.hidden,
    required super.child,
  });
  final List<_Part> items;
  final bool hidden;

  static _SyncReadout? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_SyncReadout>();

  @override
  bool updateShouldNotify(_SyncReadout oldWidget) =>
      hidden != oldWidget.hidden || !listEquals(items, oldWidget.items);
}

IconData? noteSyncToolbarIcon(BuildContext context, {bool menuOpen = false}) {
  final state = _SyncReadout.of(context);
  if (state == null || state.hidden) return null;
  final items = state.items;
  // Keep the menu anchored if the last task finishes while it is open.
  if (items.isEmpty) return menuOpen ? LucideIcons.cloud : null;
  if (items.length > 1 && items.last.$1 == LucideIcons.arrowDown) {
    return LucideIcons.arrowUpDown;
  }
  return items.last.$1;
}

Widget noteSyncToolbarMenu(BuildContext context) {
  final items = _SyncReadout.of(context)?.items ?? const <_Part>[];
  final sync = NoteSyncScope.maybeOf(context);
  final destination = sync?.waitingSyncRelay == null
      ? null
      : sync?.relayDestination;
  final target = destination?.target;
  return ConstrainedBox(
    constraints: const BoxConstraints(
      minWidth: noteCommandMenuMinWidth,
      maxWidth: 320,
    ),
    child: noteCommandMenuEntries<void>(
      compactReadOnly: items.length <= 1 && destination == null,
      entries: [
        for (final (icon, label, count)
            in items.isEmpty ? [(LucideIcons.cloud, '暂无任务', null)] : items)
          PopupMenuItem<void>(
            enabled: false,
            child: DefaultTextStyle.merge(
              style: TextStyle(color: NoteGlassSurface.foregroundOf(context)),
              child: noteMenuRow(context, icon, _description(label, count)),
            ),
          ),
        if (destination != null && target != null && sync != null)
          PopupMenuItem<void>(
            enabled: false,
            child: Text(
              [
                sync.describeDevice(target),
                if (target.spaceId != 'library') target.spaceId,
                '批次 ${destination.sequence}',
              ].join('\n'),
              textAlign: TextAlign.center,
              style: TextStyle(color: NoteGlassSurface.foregroundOf(context)),
            ),
          ),
      ],
      onSelected: (_) {},
    ),
  );
}

class NoteSyncStatusBar extends StatelessWidget {
  const NoteSyncStatusBar({super.key, this.ownLine = false, this.onOpen});
  final bool ownLine;
  final VoidCallback? onOpen;

  static String? _relayLabel(NoteSyncController? sync) {
    if (sync == null || sync.waitingSyncRelay == null) return null;
    final target = sync.relayDestination?.target;
    if (target == null) return null;
    final name = sync.labelFor(target);
    // A default application name or a shared name alone cannot identify a peer.
    final ambiguous =
        name == '冬冉Note' ||
        name == '未命名设备' ||
        sync.devices.any(
          (peer) => peer.route != target.route && sync.labelFor(peer) == name,
        );
    return ambiguous ? sync.describeDevice(target) : name;
  }

  @override
  Widget build(BuildContext context) {
    final state = _SyncReadout.of(context);
    final items = state?.items ?? const <_Part>[];
    final sync = NoteSyncScope.maybeOf(context);
    final relayLabel = _relayLabel(sync);
    final style = Theme.of(context).textTheme.bodyMedium!.copyWith(
      color: NoteGlassSurface.foregroundOf(context),
      fontWeight: FontWeight.w600,
    );
    final iconColor = NoteGlassSurface.accentForegroundOf(context);
    // When several states coexist, the arrows and counts carry direction.
    // Reserve the short label for the reason, e.g. ↑ 3  ↓ 2  冲突 1.
    Widget item(_Part part, {bool showIcon = true}) {
      final (icon, label, count) = part;
      final device = icon == LucideIcons.cloud ? relayLabel : null;
      final showLabel =
          items.length == 1 ||
          (part == items.last &&
              (icon != LucideIcons.arrowDown || count == null));
      return Semantics(
        container: true,
        label: device == null ? _description(label, count) : '$device，$label',
        excludeSemantics: true,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (showIcon)
              Icon(icon, size: LibraryControls.iconSize, color: iconColor),
            if (device != null) ...[
              if (showIcon) const SizedBox(width: 4),
              Flexible(
                child: Text(
                  device,
                  key: const ValueKey('library-relay-device'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: style,
                ),
              ),
              Text(showIcon ? ' · ' : '·', style: style),
            ],
            if (showLabel) ...[
              if (device == null) const SizedBox(width: 4),
              if (device == null)
                Flexible(child: Text(label, style: style))
              else
                Text(label, style: style),
            ],
            if (count != null) ...[
              const SizedBox(width: 4),
              Text('$count', style: style),
            ],
          ],
        ),
      );
    }

    final key = ValueKey((
      items.map((p) => _description(p.$2, p.$3)).join('/'),
      relayLabel,
    ));
    final inlineDevice =
        !ownLine &&
        LibraryControls.phone(context) &&
        items.length == 2 &&
        items.first.$3 != null &&
        items.last.$1 == LucideIcons.cloud &&
        relayLabel != null;
    final indicator = NoteGlassSurface(
      radius: LibraryControls.radius,
      child: Padding(
        padding: LibraryControls.statusPadding,
        child: AnimatedSize(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          child: NoteContentTransition(
            fadeThrough: true,
            child: Wrap(
              key: key,
              spacing: inlineDevice ? 4 : 8,
              runSpacing: 2,
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                for (final part in items)
                  item(part, showIcon: !inlineDevice || part != items.last),
              ],
            ),
          ),
        ),
      ),
    );
    final actionable =
        onOpen != null &&
        sync != null &&
        (sync.waitingSyncRelay != null ||
            sync.conflictCount > 0 ||
            sync.failure != null ||
            sync.waitingRecovery > 0 ||
            sync.waitingMobile ||
            sync.waitingAuthorization > 0);
    return NotePresence(
      axis: ownLine ? Axis.vertical : Axis.horizontal,
      alignment: ownLine ? Alignment.topRight : Alignment.centerRight,
      visible: items.isNotEmpty && state?.hidden == false,
      child: Padding(
        padding: ownLine
            ? const EdgeInsets.symmetric(vertical: 4)
            : EdgeInsets.only(right: inlineDevice ? 4 : 10),
        child: Semantics(
          liveRegion: true,
          child: Stack(
            alignment: Alignment.center,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(
                  minWidth: LibraryControls.target,
                  minHeight: LibraryControls.target,
                ),
                child: Center(
                  widthFactor: 1,
                  heightFactor: 1,
                  child: IgnorePointer(child: indicator),
                ),
              ),
              if (actionable)
                Positioned.fill(
                  child: Semantics(
                    label: '查看同步',
                    button: true,
                    child: InkWell(
                      key: const ValueKey('library-sync-status'),
                      borderRadius: BorderRadius.circular(
                        LibraryControls.radius,
                      ),
                      onTap: onOpen,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
