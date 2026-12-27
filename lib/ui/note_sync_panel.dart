import 'dart:async';

import 'package:flutter/foundation.dart'
    show kIsWeb, defaultTargetPlatform, TargetPlatform;
import 'package:flutter/services.dart';

import '../data/library_repository.dart';
import '../data/note_sync_merge.dart';
import '../data/note_sync_projection.dart';
import 'note_merge_dialog.dart';

import 'package:qr/qr.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../platform/note_sync_controller.dart';
import 'common.dart';
import 'library_background.dart';
import 'file_delivery_actions.dart';
import 'note_dialog.dart';
import 'note_dialog_route.dart';
import 'menu_motion.dart';
import 'preference_group.dart';
import 'note_menu.dart' show NoteGlassSurface, noteDestructiveButtonStyleFor;
import 'note_sync_local_scope_dialog.dart';
import 'note_sync_status.dart'
    show noteSyncDeviceConnectionStatus, noteSyncRelayStatus;

export 'note_sync_status.dart' show noteSyncStatus;

part 'note_sync_account_section.dart';

IconData _platformIcon(String platform) => switch (platform.toLowerCase()) {
  'android' || 'ios' => LucideIcons.smartphone,
  'ipados' => LucideIcons.tablet,
  _ => LucideIcons.monitor,
};

Future<void> showNoteSyncPanel(
  BuildContext context,
  NoteSyncController controller, {
  LibraryRepository? repository,
}) => Navigator.of(context).push<void>(
  MaterialPageRoute<void>(
    builder: (context) {
      final page = Scaffold(
        backgroundColor: Colors.transparent,
        body: LibraryGlassSurface(
          child: SafeArea(
            child: Focus(
              autofocus: true,
              onKeyEvent: (_, event) {
                if (event is! KeyDownEvent ||
                    event.logicalKey != LogicalKeyboardKey.escape ||
                    ModalRoute.isCurrentOf(context) != true) {
                  return KeyEventResult.ignored;
                }
                unawaited(Navigator.of(context).maybePop());
                return KeyEventResult.handled;
              },
              child: NoteSyncPanel(
                controller: controller,
                repository: repository,
              ),
            ),
          ),
        ),
      );
      return repository == null
          ? Material(child: page)
          : LibraryBackground(
              repository: repository,
              blurWallpaper: true,
              child: page,
            );
    },
  ),
);

class NoteSyncPanel extends StatefulWidget {
  const NoteSyncPanel({
    super.key,
    required this.controller,
    this.repository,
    this.onBack,
  });
  final VoidCallback? onBack;
  final LibraryRepository? repository;
  final NoteSyncController controller;

  @override
  State<NoteSyncPanel> createState() => _NoteSyncPanelState();
}

class _NoteSyncPanelState extends State<NoteSyncPanel> {
  bool _working = false;
  String? _error;
  List<NoteSyncConflict>? _conflicts;
  (int, int)? _requestedConflicts;
  bool _fetchingConflicts = false;
  bool _conflictReadFailed = false;
  final _scroll = ScrollController();
  final _conflictHeading = GlobalKey();
  // Login moves the command into the account group. Keep its fade-through
  // and pointer cancellation alive while its parent changes.
  final _actionTransition = GlobalKey();
  int _accountRefresh = 0;
  String? _activityOwner;
  Map<(String, String), DateTime> _connections = {};

  void _updateConnections(NoteSyncAccount account) {
    setState(() {
      _activityOwner = controller.installationId;
      _connections = {
        for (final entry in account.installations)
          if (!entry.current && entry.lastActiveAt != null)
            (entry.device.deviceId, entry.device.installationId):
                entry.lastActiveAt!,
      };
    });
  }

  DateTime? _connectionFor(NoteSyncDevice device) =>
      _activityOwner == controller.installationId
      ? _connections[(device.deviceId, device.installationId)]
      : null;

  String _peerInfo(NoteSyncDevice device) =>
      _deviceContext(controller, device, _connectionFor(device));

  @override
  void initState() {
    super.initState();
    controller.addListener(_scheduleConflicts);
    _scheduleConflicts();
  }

  void _scheduleConflicts() {
    final count = controller.registered ? controller.conflictCount : 0;
    final revision = (count, controller.conflictSequence);
    if (revision == _requestedConflicts || _fetchingConflicts) return;
    _requestedConflicts = revision;
    _conflictReadFailed = false;
    if (count == 0) {
      _conflicts = null;
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _requestedConflicts == revision) {
        unawaited(_loadConflicts());
      }
    });
  }

  Future<void> _loadConflicts() async {
    if (_fetchingConflicts || !controller.registered) return;
    _fetchingConflicts = true;
    try {
      final rows = List.of(await controller.listConflicts())
        ..sort((a, b) => b.timestampMillis.compareTo(a.timestampMillis));
      if (mounted) {
        setState(() {
          _conflicts = rows;
          _conflictReadFailed = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _conflictReadFailed = true);
    } finally {
      _fetchingConflicts = false;
      if (mounted) _scheduleConflicts();
    }
  }

  NoteSyncController get controller => widget.controller;
  bool get _busy => _working || controller.busy || controller.loading;
  // Sync belongs to the application, not this route. Only an interactive
  // sign-in handoff needs the panel to remain mounted.
  bool _authorizing = false;

  Future<void> _run(
    Future<void> Function() action, {
    bool queue = false,
    bool signIn = false,
  }) async {
    if (_busy && !queue) return;
    setState(() {
      _working = true;
      _authorizing = signIn;
      _error = null;
    });
    try {
      await action();
    } catch (error) {
      // Live failures are rendered from the controller. A second local copy
      // would outlive recovery while this panel is open.
      if (mounted &&
          !controller.initializationFailed &&
          controller.failure == null) {
        setState(
          () => _error = switch (error) {
            StateError() => error.message,
            UnsupportedError() => error.message ?? '',
            FormatException() => error.message,
            _ => error.toString(),
          },
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _working = false;
          _authorizing = false;
        });
      }
    }
  }

  NoteLoginRequest? _request;
  Timer? _pollTimer;
  bool _browser = false;

  Future<void> _login({required bool browser}) => _run(() async {
    final owner = controller;
    final request = await owner.beginLogin();
    if (request == null) return;
    if (!mounted) {
      await owner.cancelLogin(request.id);
      return;
    }
    setState(() {
      _request = request;
      _browser = browser;
    });
    if (browser) {
      var launched = false;
      try {
        launched = await launchUrl(
          request.browserUrl,
          mode: LaunchMode.externalApplication,
        );
      } catch (_) {
        launched = false;
      }
      if (!mounted || _request != request) return;
      if (!launched) {
        await _cancelLogin();
        throw StateError('无法打开系统浏览器');
      }
    }
    _schedulePoll(request);
  }, signIn: true);

  void _schedulePoll(NoteLoginRequest request) {
    _pollTimer = Timer(const Duration(seconds: 2), () async {
      if (!mounted || _request != request) return;
      try {
        final finished = await controller.pollLogin(request.id);
        if (!mounted || _request != request) return;
        if (finished) {
          setState(() => _request = null);
        } else {
          _schedulePoll(request);
        }
      } catch (error) {
        if (!mounted || _request != request) return;
        setState(
          () => _error = error is StateError ? error.message : '登录未完成，请重新登录',
        );
        await _cancelLogin();
      }
    });
  }

  Future<void> _cancelLogin() async {
    _pollTimer?.cancel();
    final request = _request;
    if (request == null) return;
    setState(() => _request = null);
    await _discard(controller, request.id);
  }

  static Future<void> _discard(NoteSyncController owner, String id) async {
    try {
      await owner.cancelLogin(id);
    } catch (_) {
      // The request is also invalidated on actor shutdown or next login.
    }
  }

  @override
  void dispose() {
    controller.removeListener(_scheduleConflicts);
    _scroll.dispose();
    _pollTimer?.cancel();
    if (_request case final request?) {
      unawaited(_discard(controller, request.id));
    }
    super.dispose();
  }

  Widget _loginOptions() {
    if (_request case final request?) {
      return Column(
        key: ValueKey(request.id),
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!_browser)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: SizedBox.square(
                dimension: 208,
                child: CustomPaint(
                  key: const ValueKey('note-login-qr'),
                  painter: _PairCode(request.qrPayload),
                ),
              ),
            ),
          Text(
            _browser ? '等待浏览器授权' : '使用 GlobalSend 扫码确认',
            textAlign: TextAlign.center,
          ),
        ],
      );
    }
    return Wrap(
      key: const ValueKey('note-login-methods'),
      spacing: 12,
      runSpacing: 8,
      children: [
        OutlinedButton.icon(
          onPressed: _busy ? null : () => _login(browser: false),
          icon: const Icon(LucideIcons.qrCode, size: 18),
          label: const Text('扫码登录'),
        ),
        OutlinedButton.icon(
          onPressed: _busy ? null : () => _login(browser: true),
          icon: const Icon(LucideIcons.globe, size: 18),
          label: const Text('账号密码登录'),
        ),
      ],
    );
  }

  Future<void> _associate() => _run(() async {
    await controller.associateWithLocalGlobalSend();
  }, signIn: true);

  Future<void> _exitSync() async {
    final failed = controller.initializationFailed;
    final confirmed = await confirmAction(
      context,
      failed ? '重置本机同步？' : '退出同步？',
      '取消本机未完成的同步和文件发送任务，保留本地笔记。重新关联后需重新授权。',
      action: failed ? '重置' : '退出',
    );
    if (!confirmed || !mounted) return;
    await _run(controller.exitSync, queue: true);
  }

  Future<void> _approve(NoteSyncDevice device) => _run(() async {
    if (await confirmAction(
      context,
      '允许${controller.labelFor(device)}写入整个资料库？',
      _peerInfo(device),
      action: '允许写入',
    )) {
      await controller.approve(device.installationId);
    }
  });

  Future<void> _stopAndReviewPending(NoteSyncPendingTarget pending) async {
    final target = pending.target;
    final stop = await confirmAction(
      context,
      '停止后续发送？',
      '「${controller.labelFor(target)}」 ${_peerInfo(target)}\n取消勾选后不再发送新改动。下一步可取消 ${pending.queuedBatchIds.length} 项待发。',
      action: '确认停发',
    );
    if (!mounted || !stop) return;
    bool stillSelected() =>
        controller.targets.any((d) => d.route == target.route);
    bool sameQueue() => controller.pendingTargets.any(
      (row) =>
          row.target.route == target.route &&
          identical(row.session, pending.session),
    );
    if (!sameQueue() || !stillSelected()) return;
    await _run(
      () => controller.setTargets({
        for (final device in controller.targets)
          if (device.route != target.route) device.installationId,
      }),
      queue: true,
    );
    if (!mounted || stillSelected() || !sameQueue()) return;
    await _cancelPending(pending);
  }

  Future<void> _cancelPending(NoteSyncPendingTarget pending) async {
    final confirmed = await confirmAction(
      context,
      '取消 ${pending.queuedBatchIds.length} 项待发？',
      '${_peerInfo(pending.target)}\n停止向「${controller.labelFor(pending.target)}」发送这些更改。保留本地笔记和待处理冲突，不影响其他设备。',
      action: '停止发送',
      destructive: true,
    );
    if (!mounted || !confirmed) return;
    await _run(() => controller.cancelPending(pending), queue: true);
  }

  (String, String, String, String)? _expandedPeer;

  Future<void> _editAlias(NoteSyncDevice device) async {
    final value = await requestText(
      context,
      '设备备注',
      value: controller.aliasFor(device) ?? '',
      hint: device.name,
    );
    if (value != null && mounted) {
      await _run(
        () => controller.managePeer(device, NotePeerAction.alias, alias: value),
        queue: true,
      );
    }
  }

  Future<void> _revoke(NoteSyncDevice device) async {
    if (await confirmAction(
          context,
          '撤回写入？',
          '${_peerInfo(device)}\n「${controller.labelFor(device)}」将无法再修改本机笔记。发送设置不变。',
          action: '撤回',
          destructive: true,
        ) &&
        mounted) {
      await _run(
        () => controller.managePeer(device, NotePeerAction.revoke),
        queue: true,
      );
    }
  }

  Future<void> _remove(
    NoteSyncDevice device,
    NoteSyncPendingTarget? pending,
  ) async {
    final count = pending?.queuedBatchIds.length ?? 0;
    final confirmed = await confirmAction(
      context,
      '移除「${controller.labelFor(device)}」？',
      '${_peerInfo(device)}\n本机停止发送，取消 $count 项待发并撤回写入。保留笔记和冲突，不退出对方账号。',
      action: '移除',
      destructive: true,
    );
    if (!mounted || !confirmed) return;
    await _run(() async {
      await controller.managePeer(
        device,
        NotePeerAction.remove,
        pending: pending,
      );
      _expandedPeer = null;
    }, queue: true);
  }

  Widget _details(NoteSyncDevice device, NoteSyncPendingTarget? pending) {
    final alias = controller.aliasFor(device);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Divider(height: 20),
        if (alias != null && device.name != device.deviceId)
          Text('设备名：${device.name}'),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            TextButton(
              onPressed: _busy ? null : () => _editAlias(device),
              child: const Text('备注'),
            ),
            if (alias != null)
              TextButton(
                onPressed: _busy
                    ? null
                    : () => _run(
                        () =>
                            controller.managePeer(device, NotePeerAction.alias),
                      ),
                child: const Text('清除备注'),
              ),
            if (controller.writableInstallations.contains(
              device.installationId,
            ))
              TextButton(
                onPressed: _busy ? null : () => _revoke(device),
                child: const Text('撤回写入'),
              ),
            if (pending != null &&
                pending.queuedBatchIds.isNotEmpty &&
                controller.targets.any((d) => d.route == device.route))
              TextButton(
                style: noteDestructiveButtonStyleFor(context),
                onPressed: _busy ? null : () => _stopAndReviewPending(pending),
                child: const Text('取消待发'),
              ),
            TextButton(
              style: noteDestructiveButtonStyleFor(context),
              onPressed: _busy ? null : () => _remove(device, pending),
              child: const Text('移除设备'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _devices() {
    final removed = controller.removedDevices;
    final hidden = removed.map((peer) => peer.route).toSet();
    final pending = {
      for (final row in controller.pendingTargets)
        if (row.queuedCount > 0 ||
            row.receivedCount > 0 ||
            row.unknownCount > 0)
          row.target.route: row,
    };
    final installations = <(String, String, String, String), NoteSyncDevice>{};
    for (final peer in [
      ...controller.devices,
      ...controller.targets,
      ...controller.savedPeers,
      ...pending.values.map((row) => row.target),
    ]) {
      installations.putIfAbsent(peer.route, () => peer);
    }
    installations.removeWhere((key, _) => hidden.contains(key));
    final listed = controller.devices.map((device) => device.route).toSet();
    final selectedIdentities = controller.targets
        .map((device) => device.route)
        .toSet();
    final selected = controller.targets.map((e) => e.installationId).toSet();
    Widget deliveryStatus(NoteSyncDevice device, {bool inline = false}) {
      final route = device.route;
      final row = pending[route];
      final label = [
        if ((row?.queuedCount ?? 0) > 0) '待发 ${row!.queuedCount}',
        if ((row?.receivedCount ?? 0) > 0) '待应用 ${row!.receivedCount}',
        if ((row?.unknownCount ?? 0) > 0) '待核对 ${row!.unknownCount}',
      ].join(' · ');
      final canCancel =
          row != null &&
          row.queuedBatchIds.isNotEmpty &&
          !selectedIdentities.contains(route);
      return NotePresence(
        key: ValueKey(('note-sync-target-status', route)),
        visible: row != null,
        axis: Axis.vertical,
        alignment: Alignment.topLeft,
        child: Padding(
          padding: EdgeInsets.only(top: inline ? 0 : 8),
          child: _replacement(
            SizedBox(
              key: ValueKey((label, canCancel)),
              width: double.infinity,
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 12,
                runSpacing: 4,
                children: [
                  Text(label),
                  if (canCancel)
                    TextButton(
                      key: ValueKey(('note-sync-cancel-pending', route)),
                      style: noteDestructiveButtonStyleFor(context).copyWith(
                        minimumSize: const WidgetStatePropertyAll(Size(44, 44)),
                      ),
                      onPressed: _busy ? null : () => _cancelPending(row),
                      child: const Text('取消待发'),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    final foreground = NoteGlassSurface.foregroundOf(context);
    Widget manage(NoteSyncDevice device, {bool compact = false}) =>
        TextButton.icon(
          key: ValueKey(('note-sync-manage', device.route)),
          style: TextButton.styleFrom(
            minimumSize: const Size(44, 44),
            padding: EdgeInsets.symmetric(horizontal: compact ? 0 : 6),
          ),
          icon: compact
              ? null
              : Icon(
                  _expandedPeer == device.route
                      ? LucideIcons.chevronUp
                      : LucideIcons.chevronDown,
                  size: 16,
                ),
          label: const Text('管理'),
          onPressed: () => setState(
            () => _expandedPeer = _expandedPeer == device.route
                ? null
                : device.route,
          ),
        );
    final relayTarget = controller.waitingSyncRelay == null
        ? null
        : controller.relayDestination?.target.route;
    Widget connection(NoteSyncDevice device) {
      final status = noteSyncDeviceConnectionStatus(controller, device);
      final text = [
        if (status != null)
          status
        else if (!listed.contains(device.route))
          '未发现',
        if (device.spaceId != 'library') device.spaceId,
        if (_connectionFor(device) case final time?) _recentConnection(time),
      ].join(' · ');
      return NotePresence(
        visible: text.isNotEmpty,
        axis: Axis.vertical,
        alignment: Alignment.centerLeft,
        child: Padding(
          padding: const EdgeInsets.only(left: 28),
          child: NoteContentTransition(
            fadeThrough: true,
            child: SizedBox(
              key: ValueKey(text),
              width: double.infinity,
              child: Text(
                text,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: NoteGlassSurface.secondaryForegroundOf(context),
                ),
              ),
            ),
          ),
        ),
      );
    }

    Widget card(NoteSyncDevice device, bool compact) => Container(
      key: ValueKey(('note-sync-target', device.route)),
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: PreferenceGroup.surfaceColor(context),
        border: Border.all(
          color: relayTarget == device.route
              ? NoteGlassSurface.accentOf(context)
              : foreground.withValues(alpha: .16),
        ),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          LayoutBuilder(
            builder: (context, bounds) {
              final isSelected = selectedIdentities.contains(device.route);
              final enabled =
                  !_busy && (listed.contains(device.route) || isSelected);
              void toggle() => _run(
                () => controller.setTargets({
                  ...selected.where((id) => id != device.installationId),
                  if (!isSelected) device.installationId,
                }),
              );
              final send = Semantics(
                checked: isSelected,
                enabled: enabled,
                button: true,
                label: '发送到此设备',
                onTap: enabled ? toggle : null,
                child: ExcludeSemantics(
                  child: TextButton(
                    key: ValueKey(('note-sync-send', device.route)),
                    style: TextButton.styleFrom(
                      textStyle: Theme.of(context).textTheme.bodyLarge,
                      foregroundColor: foreground,
                      minimumSize: const Size(44, 44),
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                    ),
                    onPressed: enabled ? toggle : null,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IgnorePointer(
                          child: ExcludeFocus(
                            child: SizedBox(
                              width: 28,
                              child: Checkbox(
                                value: isSelected,
                                activeColor: NoteGlassSurface.accentOf(context),
                                checkColor: Colors.white,
                                side: BorderSide(
                                  color: NoteGlassSurface.secondaryForegroundOf(
                                    context,
                                  ),
                                  width: 1.5,
                                ),
                                materialTapTargetSize:
                                    MaterialTapTargetSize.shrinkWrap,
                                onChanged: enabled ? (_) {} : null,
                              ),
                            ),
                          ),
                        ),
                        const Text('发送到此设备'),
                      ],
                    ),
                  ),
                ),
              );
              final platform = controller.platformFor(device);
              final showPlatform = platform.isNotEmpty;
              final theme = Theme.of(context);
              final secondary = <Widget>[
                if (showPlatform)
                  Text(
                    platform,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: foreground.withValues(alpha: .7),
                    ),
                  ),
              ];
              final largeText = MediaQuery.textScalerOf(context).scale(14) / 14;
              final separateLine = compact && bounds.maxWidth < 230 * largeText;
              final heading = Row(
                children: [
                  Icon(_platformIcon(device.platform), size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Wrap(
                      spacing: 10,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          controller.labelFor(device),
                          style: Theme.of(context).textTheme.bodyLarge
                              ?.copyWith(fontWeight: FontWeight.w600),
                        ),
                        if (!separateLine) ...secondary,
                      ],
                    ),
                  ),
                ],
              );
              double textWidth(String text, TextStyle? style) {
                final painter = TextPainter(
                  text: TextSpan(text: text, style: style),
                  textDirection: Directionality.of(context),
                  textScaler: MediaQuery.textScalerOf(context),
                )..layout();
                final width = painter.width;
                painter.dispose();
                return width;
              }

              if (compact) {
                final inline = isSelected && bounds.maxWidth >= 250 * largeText;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(child: heading),
                        if (device.spaceId == 'library') ...[
                          const SizedBox(width: 6),
                          manage(device, compact: true),
                        ],
                      ],
                    ),
                    if (separateLine && secondary.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(left: 28),
                        child: Wrap(
                          spacing: 10,
                          runSpacing: 4,
                          children: secondary,
                        ),
                      ),
                    if (inline)
                      Row(
                        children: [
                          Expanded(child: deliveryStatus(device, inline: true)),
                          const SizedBox(width: 8),
                          send,
                        ],
                      )
                    else ...[
                      Align(alignment: Alignment.centerRight, child: send),
                      deliveryStatus(device),
                    ],
                  ],
                );
              }
              final headingWidth =
                  28 +
                  textWidth(
                    controller.labelFor(device),
                    theme.textTheme.bodyLarge?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ) +
                  (showPlatform
                      ? 10 + textWidth(platform, theme.textTheme.bodyMedium)
                      : 0);
              final sendWidth =
                  36 + textWidth('发送到此设备', theme.textTheme.bodyLarge);
              return headingWidth + 12 + sendWidth <= bounds.maxWidth
                  ? Row(
                      children: [
                        Expanded(child: heading),
                        const SizedBox(width: 12),
                        send,
                      ],
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        heading,
                        Align(alignment: Alignment.centerRight, child: send),
                      ],
                    );
            },
          ),
          connection(device),
          if (!compact) deliveryStatus(device),
          Wrap(
            alignment: compact ? WrapAlignment.end : WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            children: [
              if (!compact && device.spaceId == 'library') manage(device),
              Wrap(
                key: ValueKey(('note-sync-receive', device.route)),
                alignment: WrapAlignment.end,
                runAlignment: WrapAlignment.end,
                spacing: 12,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  ConstrainedBox(
                    constraints: BoxConstraints(minHeight: 44),
                    child: Align(
                      widthFactor: 1,
                      heightFactor: 1,
                      alignment: Alignment.centerLeft,
                      child: Text('接收对方修改'),
                    ),
                  ),
                  _replacement(
                    KeyedSubtree(
                      key: ValueKey(
                        controller.writableInstallations.contains(
                          device.installationId,
                        ),
                      ),
                      child:
                          controller.writableInstallations.contains(
                                device.installationId,
                              ) &&
                              (device.spaceId == 'library' ||
                                  listed.contains(device.route) ||
                                  selectedIdentities.contains(device.route))
                          ? ConstrainedBox(
                              constraints: BoxConstraints(minHeight: 44),
                              child: Align(
                                widthFactor: 1,
                                heightFactor: 1,
                                child: Text('已允许'),
                              ),
                            )
                          : OutlinedButton(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: foreground,
                                side: BorderSide(
                                  color: foreground.withValues(alpha: .28),
                                ),
                                minimumSize: const Size(44, 44),
                              ),
                              onPressed:
                                  _busy ||
                                      (device.spaceId != 'library' &&
                                          !listed.contains(device.route) &&
                                          !selectedIdentities.contains(
                                            device.route,
                                          ))
                                  ? null
                                  : () => _approve(device),
                              child: const Text('允许写入'),
                            ),
                    ),
                  ),
                ],
              ),
            ],
          ),
          NotePresence(
            visible: _expandedPeer == device.route,
            axis: Axis.vertical,
            alignment: Alignment.topLeft,
            child: _details(device, pending[device.route]),
          ),
        ],
      ),
    );

    return _replacement(
      Column(
        key: ValueKey((
          installations.keys.toList().toString(),
          removed.isNotEmpty,
        )),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (installations.isEmpty && removed.isEmpty)
            const Text('暂无同组 Note 设备'),
          if (installations.isNotEmpty)
            LayoutBuilder(
              builder: (context, bounds) {
                final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
                final columns =
                    installations.length > 1 && bounds.maxWidth >= 800 * scale
                    ? 2
                    : 1;
                final width = (bounds.maxWidth - 12 * (columns - 1)) / columns;
                final compact = width < 345 * scale;
                return Wrap(
                  spacing: 12,
                  children: [
                    for (final device in installations.values)
                      SizedBox(width: width, child: card(device, compact)),
                  ],
                );
              },
            ),
          if (removed.isNotEmpty)
            PreferenceGroup(
              children: [
                ExpansionTile(
                  shape: const Border(),
                  collapsedShape: const Border(),
                  childrenPadding: const EdgeInsets.symmetric(horizontal: 12),
                  tilePadding: const EdgeInsets.symmetric(horizontal: 12),
                  title: const Text('已移除'),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('${removed.length}'),
                      const SizedBox(width: 6),
                      const Icon(LucideIcons.chevronDown, size: 18),
                    ],
                  ),
                  children: [
                    for (final device in removed)
                      ListTile(
                        key: ValueKey(('note-sync-removed', device.route)),
                        contentPadding: EdgeInsets.zero,
                        title: Text(controller.labelFor(device)),
                        subtitle: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (_peerInfo(device).isNotEmpty)
                              Text(_peerInfo(device)),
                            if (pending.containsKey(device.route))
                              deliveryStatus(device),
                          ],
                        ),
                        trailing: OutlinedButton(
                          onPressed: _busy
                              ? null
                              : () => _run(
                                  () => controller.managePeer(
                                    device,
                                    NotePeerAction.restore,
                                  ),
                                ),
                          child: const Text('恢复'),
                        ),
                      ),
                  ],
                ),
              ],
            ),
        ],
      ),
      fadeThrough: true,
    );
  }

  String _title(NoteSyncConflict row) {
    final key = row.objectId;
    if (key.startsWith('notebook/')) {
      return widget.repository?.catalogEntry(key.substring(9))?.title ??
          '已删除的笔记';
    }
    if (key.startsWith('folder/')) {
      return widget.repository?.folders
              .where((f) => f.id == key.substring(7))
              .firstOrNull
              ?.name ??
          '已删除的文件夹';
    }
    return key.contains('/') ? '笔记' : key;
  }

  String _origin(NoteSyncConflict row) {
    final peers = [
      ...controller.devices,
      ...controller.targets,
      ...controller.savedPeers,
      ...controller.removedDevices,
    ];
    final peer = peers.where((d) => d.deviceId == row.sourceDevice).firstOrNull;
    final source = peer == null ? '其他设备' : controller.describeDevice(peer);
    final time = DateTime.fromMillisecondsSinceEpoch(row.timestampMillis);
    String two(int n) => n.toString().padLeft(2, '0');
    return '$source · ${two(time.month)}-${two(time.day)} ${two(time.hour)}:${two(time.minute)}';
  }

  Future<void> _resolve(NoteSyncConflict row) => _run(() async {
    final repo = widget.repository!;
    final local = await controller.readMergeLocal(row);
    final other = await repo.readSyncRevision(row.remoteRevision);
    if (!mounted) return;
    final remote = other?.projection;
    if (remote == null) throw StateError('对方版本没有正文，可展开查看保留的版本');
    NoteSyncProjection? base;
    if (row.baseRevision case final id?) {
      try {
        base = (await repo.readSyncRevision(id))?.projection;
      } on FormatException {
        // Missing baseline: let the user compare the two actual branches.
      }
    }
    if (!mounted) return;
    final plan = NoteMergePlan(local: local, remote: remote, base: base);
    final result = await showNoteMergeDialog(
      context,
      repository: repo,
      plan: plan,
      title: _title(row),
    );
    if (result == null || !mounted) return;
    await controller.commitMerge(row, expectedLocal: local, merged: result);
  }, queue: true);

  Widget _conflictSection() {
    final groups = <String, List<NoteSyncConflict>>{};
    for (final row in _conflicts ?? const <NoteSyncConflict>[]) {
      groups.putIfAbsent(row.objectId, () => []).add(row);
    }
    final theme = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          key: _conflictHeading,
          children: [
            Icon(
              LucideIcons.gitMerge,
              size: 18,
              color: NoteGlassSurface.accentForegroundOf(context),
            ),
            const SizedBox(width: 8),
            Text('冲突 ${controller.conflictCount}', style: theme.titleMedium),
          ],
        ),
        if (_conflictReadFailed)
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              const Text('冲突列表读取失败'),
              TextButton(onPressed: _loadConflicts, child: const Text('重新加载')),
            ],
          ),
        for (final rows in groups.values)
          _ConflictEntry(
            key: ValueKey(rows.first.objectId),
            title: _title(rows.first),
            source: _origin(rows.first),
            versions: rows.length,
            action: _canMerge(rows.first) ? _processButton(rows.first) : null,
            children: () => [
              for (final row in rows)
                if (rows.length == 1)
                  ..._versions(row)
                else
                  ExpansionTile(
                    key: ValueKey(row.id),
                    tilePadding: const EdgeInsets.only(left: 8),
                    title: Text(_origin(row)),
                    trailing: _canMerge(row) ? _processButton(row) : null,
                    children: _versions(row),
                  ),
            ],
          ),
        const SizedBox(height: 16),
      ],
    );
  }

  bool _canMerge(NoteSyncConflict row) =>
      widget.repository != null &&
      row.type == 'note-structured' &&
      row.objectId.startsWith('notebook/');

  Widget _processButton(NoteSyncConflict row) => TextButton(
    key: ValueKey(('process', row.id)),
    style: TextButton.styleFrom(
      minimumSize: const Size(44, 44),
      foregroundColor: NoteGlassSurface.accentForegroundOf(context),
      padding: const EdgeInsets.symmetric(horizontal: 8),
    ),
    onPressed: _working ? null : () => _resolve(row),
    child: const Text('处理'),
  );

  List<Widget> _versions(NoteSyncConflict row) => [
    _version('本机版本', row.localRevision),
    _version('对方版本', row.remoteRevision),
    if (row.baseRevision case final base?) _version('共同基线', base),
  ];

  Widget _version(String label, String contentId) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(label),
        const SizedBox(height: 8),
        IgnorePointer(
          ignoring: _busy,
          child: FileDeliveryActions(
            onBusyChanged: (busy) {
              if (mounted) setState(() => _working = busy);
            },
            prepare: (_) async {
              final file = await controller.exportVersion(contentId);
              return PreparedNoteFile(
                bytes: file.bytes,
                filename: file.filename,
                mimeType: file.mimeType,
              );
            },
          ),
        ),
      ],
    ),
  );

  Widget _replacement(Widget child, {bool fadeThrough = false}) => AnimatedSize(
    duration: const Duration(milliseconds: 220),
    curve: Curves.easeInOutCubic,
    alignment: Alignment.topLeft,
    child: NoteContentTransition(
      fadeThrough: fadeThrough,
      layoutBuilder: (current, previous) => Stack(
        alignment: Alignment.topLeft,
        children: [
          for (final old in previous)
            Positioned.fill(
              child: OverflowBox(
                alignment: Alignment.topLeft,
                minHeight: 0,
                maxHeight: double.infinity,
                child: old,
              ),
            ),
          ?current,
        ],
      ),
      child: child,
    ),
  );

  Widget _deliveryAction(NoteSyncRelayRequest? request) {
    if (request == null) return _syncAction(null);
    final destination = controller.relayDestination;
    final target = destination?.target;
    return Wrap(
      key: const ValueKey('note-sync-command'),
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 12,
      runSpacing: 4,
      children: [
        if (target != null)
          Wrap(
            spacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              const Icon(LucideIcons.arrowUpRight, size: 18),
              Text(
                controller.labelFor(target),
                key: const ValueKey('note-sync-relay-target'),
                style: Theme.of(context).textTheme.titleSmall,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              if (_peerInfo(target).isNotEmpty) Text(_peerInfo(target)),
              if (target.spaceId != 'library') Text(target.spaceId),
              if (destination != null) Text('批次 ${destination.sequence}'),
            ],
          ),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(LucideIcons.cloud, size: 18),
            const SizedBox(width: 6),
            Text(noteSyncRelayStatus(controller)),
            const SizedBox(width: 12),
            _syncAction(request),
          ],
        ),
      ],
    );
  }

  Widget _syncAction(NoteSyncRelayRequest? request) => FilledButton(
    key: const ValueKey('note-sync-now'),
    style: FilledButton.styleFrom(minimumSize: const Size(64, 44)),
    onPressed: _busy
        ? null
        : () => _run(
            request == null
                ? controller.synchronize
                : () => controller.approveSyncRelay(request),
          ),
    child: Text(request == null ? '立即同步' : '中继'),
  );

  void _back() {
    if (widget.onBack case final back?) {
      back();
    } else {
      unawaited(Navigator.of(context).maybePop());
    }
  }

  void _returnToTasks() {
    const duration = Duration(milliseconds: 220);
    final heading = _conflictHeading.currentContext;
    if (heading != null && controller.conflictCount > 0) {
      unawaited(
        Scrollable.ensureVisible(
          heading,
          duration: duration,
          curve: Curves.easeInOutCubic,
        ),
      );
    } else {
      unawaited(
        _scroll.animateTo(0, duration: duration, curve: Curves.easeInOutCubic),
      );
    }
  }

  void _showConnection() => showNoteDialog<void>(
    context: context,
    builder: (detailsContext) => NoteDialog(
      title: '连接信息',
      width: 420,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SelectableText(controller.origin ?? ''),
          const SizedBox(height: 8),
          SelectableText('本机：${controller.deviceId ?? ''}'),
          if (controller.installationId case final installation?)
            SelectableText('安装 ID：$installation'),
          Row(
            children: [
              Expanded(child: Text(controller.deviceName ?? '本机名称')),
              IconButton(
                tooltip: '修改本机名称',
                icon: const Icon(LucideIcons.pencil, size: 18),
                onPressed: () async {
                  final name = await requestText(
                    detailsContext,
                    '修改本机名称',
                    value: controller.deviceName ?? '',
                  );
                  if (name == null || !detailsContext.mounted || !mounted) {
                    return;
                  }
                  Navigator.pop(detailsContext);
                  await _run(() => controller.renameDevice(name), queue: true);
                },
              ),
            ],
          ),
          if (controller.supportsLocalEnrollment)
            TextButton(
              key: const ValueKey('note-sync-local-scope'),
              onPressed: () => showNoteDialog<void>(
                context: detailsContext,
                barrierDismissible: false,
                builder: (_) =>
                    NoteSyncLocalScopeDialog(controller: controller),
              ),
              child: const Text('同机可信应用'),
            ),
        ],
      ),
      actions: [
        if (controller.canExitSync)
          TextButton(
            key: const ValueKey('note-sync-exit'),
            onPressed: () {
              Navigator.pop(detailsContext);
              unawaited(_exitSync());
            },
            child: const Text('退出同步'),
          ),
        TextButton(
          onPressed: () => Navigator.pop(detailsContext),
          child: const Text('关闭'),
        ),
      ],
    ),
  );

  Widget _connectionActions() => NotePresence(
    visible: controller.registered || controller.initializationFailed,
    axis: Axis.horizontal,
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        NotePresence(
          visible:
              controller.registered &&
              (controller.conflictCount > 0 ||
                  (_expandedPeer != null &&
                      controller.waitingSyncRelay != null)),
          axis: Axis.horizontal,
          child: IconButton(
            key: const ValueKey('note-sync-tasks'),
            tooltip: controller.conflictCount > 0 ? '查看冲突' : '查看中继',
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
            icon: Icon(
              controller.conflictCount > 0
                  ? LucideIcons.gitMerge
                  : LucideIcons.cloud,
              size: 20,
            ),
            onPressed: _returnToTasks,
          ),
        ),
        if (controller.initializationFailed && controller.canExitSync)
          IconButton(
            key: const ValueKey('note-sync-reset'),
            tooltip: '重置本机同步',
            onPressed: _busy ? null : _exitSync,
            icon: const Icon(LucideIcons.logOut, size: 20),
          ),
        if (controller.registered)
          IconButton(
            key: const ValueKey('note-sync-info'),
            tooltip: '连接信息',
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
            onPressed: _showConnection,
            icon: const Icon(LucideIcons.info, size: 20),
          ),
        IconButton(
          key: const ValueKey('note-sync-refresh'),
          tooltip: controller.initializationFailed ? '重新初始化' : '刷新设备',
          constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
          onPressed: _busy
              ? null
              : () => _run(
                  controller.initializationFailed
                      ? controller.initialize
                      : () async {
                          _accountRefresh++;
                          await controller.refresh();
                        },
                ),
          icon: const Icon(LucideIcons.refreshCw, size: 20),
        ),
      ],
    ),
  );

  Widget _primaryAction() => NoteContentTransition(
    key: _actionTransition,
    fadeThrough: true,
    child: KeyedSubtree(
      key: ValueKey(
        controller.registered
            ? (controller.waitingSyncRelay ?? 'registered-actions')
            : _request != null
            ? 'login-pending'
            : 'configuration-actions',
      ),
      child: controller.registered
          ? _deliveryAction(controller.waitingSyncRelay)
          : _request != null
          ? OutlinedButton(
              onPressed: _busy ? null : _cancelLogin,
              child: const Text('取消登录'),
            )
          : controller.supportsLocalAssociation
          ? FilledButton(
              key: const ValueKey('note-sync-configure'),
              onPressed: _busy ? null : _associate,
              child: const Text('关联 GlobalSend'),
            )
          : const SizedBox.shrink(),
    ),
  );

  Widget _tasksAndDevices() => LayoutBuilder(
    builder: (context, bounds) {
      final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
      final wide = bounds.maxWidth >= 840 * scale;
      final conflicts = NotePresence(
        visible: controller.registered && controller.conflictCount > 0,
        axis: wide ? Axis.horizontal : Axis.vertical,
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: wide ? bounds.maxWidth * .44 : bounds.maxWidth,
          child: Padding(
            padding: EdgeInsets.only(right: wide ? 20 : 0),
            child: _conflictSection(),
          ),
        ),
      );
      final devices = NotePresence(
        key: const ValueKey('note-sync-devices-presence'),
        visible: controller.registered,
        axis: Axis.vertical,
        alignment: Alignment.topLeft,
        child: _devices(),
      );
      return Flex(
        direction: wide ? Axis.horizontal : Axis.vertical,
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          conflicts,
          if (wide) Expanded(child: devices) else devices,
        ],
      );
    },
  );

  Widget _content() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: [
      NotePresence(
        key: const ValueKey('note-sync-busy-presence'),
        visible: _busy,
        axis: Axis.vertical,
        child: const LinearProgressIndicator(),
      ),
      if (controller.supportsIndependentLogin)
        NotePresence(
          visible: !controller.registered,
          axis: Axis.vertical,
          alignment: Alignment.topLeft,
          child: Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: NoteContentTransition(
              fadeThrough: true,
              child: _loginOptions(),
              layoutBuilder: (current, previous) => Stack(
                alignment: Alignment.topLeft,
                children: [...previous, ?current],
              ),
            ),
          ),
        ),

      LayoutBuilder(
        builder: (context, bounds) {
          final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
          final split =
              controller.registered &&
              controller.conflictCount == 0 &&
              bounds.maxWidth >= 840 * scale;
          final localWidth = split
              ? (bounds.maxWidth * .42).clamp(360.0 * scale, 456.0 * scale)
              : bounds.maxWidth;
          return Wrap(
            spacing: 20,
            runSpacing: 18,
            children: [
              SizedBox(width: localWidth, child: _localControls()),
              SizedBox(
                width: split
                    ? bounds.maxWidth - localWidth - 20
                    : bounds.maxWidth,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (controller.registered && controller.conflictCount == 0)
                      const PreferenceHeading('同步设备'),
                    _tasksAndDevices(),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    ],
  );

  Widget _localControls() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (controller.registered) ...[
        PreferenceHeading(
          controller.supportsAccountManagement ? '账号与本机' : '本机',
        ),
        PreferenceGroup(
          children: [
            if (controller.supportsAccountManagement)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 6, 4, 0),
                child: _AccountSection(
                  key: ValueKey((controller, controller.installationId)),
                  controller: controller,
                  refresh: _accountRefresh,
                  onLoaded: _updateConnections,
                ),
              ),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(4, 6, 12, 10),
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 8,
                children: [
                  TextButton(
                    style: TextButton.styleFrom(
                      foregroundColor: NoteGlassSurface.foregroundOf(context),
                      minimumSize: const Size(44, 44),
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                    ),
                    onPressed: _showConnection,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Text(
                            '本机：${controller.deviceName ?? '未命名设备'}',
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                        ),
                        const SizedBox(width: 4),
                        const Icon(LucideIcons.chevronRight, size: 18),
                      ],
                    ),
                  ),
                  _primaryAction(),
                ],
              ),
            ),
            if (widget.repository case final repo?
                when !kIsWeb && defaultTargetPlatform == TargetPlatform.android)
              ValueListenableBuilder(
                valueListenable: repo.preferences,
                builder: (context, settings, _) => SwitchListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 14),
                  title: const Text('使用移动数据自动同步'),
                  value: settings['mobileDataAutoSync'] == true,
                  onChanged: (v) => guarded(
                    context,
                    () => repo.saveSettings({'mobileDataAutoSync': v}),
                  ),
                ),
              ),
          ],
        ),
      ] else
        Align(alignment: Alignment.centerLeft, child: _primaryAction()),
      NotePresence(
        key: const ValueKey('note-sync-error-presence'),
        visible: (_error ?? controller.failure) != null,
        axis: Axis.vertical,
        alignment: Alignment.topLeft,
        child: Padding(
          padding: const EdgeInsets.only(top: 12),
          child: _replacement(
            Text(
              _error ?? controller.failure ?? '',
              key: ValueKey(_error ?? controller.failure),
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        ),
      ),
      NotePresence(
        visible: controller.registered && controller.waitingRecovery > 0,
        axis: Axis.vertical,
        alignment: Alignment.topLeft,
        child: Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(LucideIcons.history, size: 18),
              const SizedBox(width: 6),
              Text('待恢复 ${controller.waitingRecovery}'),
            ],
          ),
        ),
      ),
      if (controller.registered && controller.waitingAuthorization > 0)
        const Padding(
          padding: EdgeInsets.only(bottom: 12),
          child: Text('待授权 · 请在对方设备上允许本机写入'),
        ),
    ],
  );

  @override
  Widget build(BuildContext context) => Theme(
    // Desktop's compact density subtracts 8 px from our 44 px controls.
    data: Theme.of(context).copyWith(visualDensity: VisualDensity.standard),
    child: _panel(),
  );

  Widget _panel() => AnimatedBuilder(
    animation: controller,
    builder: (context, _) => PopScope<void>(
      canPop: !_authorizing && widget.onBack == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_authorizing && widget.onBack != null) _back();
      },
      child: LayoutBuilder(
        builder: (context, bounds) {
          final compact = bounds.maxWidth < 600;
          final inset = compact ? 16.0 : 28.0;
          final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
          final multiple =
              controller.devices.length > 1 ||
              controller.targets.length > 1 ||
              controller.pendingTargets.length > 1;
          final maxWidth = (multiple ? 1440.0 : 1100.0) * scale;
          final extra = (bounds.maxWidth - inset * 2 - maxWidth).clamp(
            0.0,
            double.infinity,
          );
          return Column(
            key: const ValueKey('note-sync-page'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: EdgeInsets.fromLTRB(
                  inset - 10,
                  compact ? 8 : 14,
                  inset - 8 + extra,
                  6,
                ),
                child: Row(
                  children: [
                    IconButton(
                      key: const ValueKey('note-sync-back'),
                      onPressed: _authorizing ? null : _back,
                      tooltip: '返回',
                      constraints: const BoxConstraints(
                        minWidth: 44,
                        minHeight: 44,
                      ),
                      icon: const Icon(LucideIcons.arrowLeft, size: 21),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        '同步',
                        style: Theme.of(context).textTheme.headlineSmall
                            ?.copyWith(fontWeight: FontWeight.bold),
                      ),
                    ),
                    _connectionActions(),
                  ],
                ),
              ),
              Expanded(
                child: SingleChildScrollView(
                  controller: _scroll,
                  padding: EdgeInsets.fromLTRB(inset, 4, inset + extra, 24),
                  child: _content(),
                ),
              ),
            ],
          );
        },
      ),
    ),
  );
}

/// Keep the decision separate from expanding the revision history. Metadata
/// uses the full line on a phone instead of competing with the action button.
class _ConflictEntry extends StatefulWidget {
  const _ConflictEntry({
    super.key,
    required this.title,
    required this.source,
    required this.versions,
    required this.action,
    required this.children,
  });

  final String title, source;
  final int versions;
  final Widget? action;
  final List<Widget> Function() children;

  @override
  State<_ConflictEntry> createState() => _ConflictEntryState();
}

class _ConflictEntryState extends State<_ConflictEntry> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).textTheme;
    final secondary = NoteGlassSurface.secondaryForegroundOf(context);
    final showVersions = _expanded && widget.versions > 1;
    final metadata = showVersions
        ? '${widget.versions} 个版本'
        : widget.versions == 1
        ? widget.source
        : '${widget.source} · ${widget.versions} 个版本';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 4),
        Semantics(
          expanded: _expanded,
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () => setState(() => _expanded = !_expanded),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
              child: LayoutBuilder(
                builder: (context, bounds) {
                  final compact =
                      bounds.maxWidth <
                      420 * MediaQuery.textScalerOf(context).scale(14) / 14;
                  final subtitle = Text(
                    metadata,
                    style: theme.bodyMedium?.copyWith(color: secondary),
                  );
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 44),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    widget.title,
                                    style: theme.bodyLarge?.copyWith(
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  if (!compact) subtitle,
                                ],
                              ),
                            ),
                            const SizedBox(width: 6),
                            if (!showVersions) ?widget.action,
                            const SizedBox(width: 8),
                            AnimatedRotation(
                              duration: const Duration(milliseconds: 220),
                              turns: _expanded ? .5 : 0,
                              child: Icon(
                                LucideIcons.chevronDown,
                                size: 18,
                                color: secondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (compact) subtitle,
                    ],
                  );
                },
              ),
            ),
          ),
        ),
        NotePresence(
          visible: _expanded,
          axis: Axis.vertical,
          alignment: Alignment.topLeft,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: _expanded ? widget.children() : const [],
          ),
        ),
        const Divider(height: 8),
      ],
    );
  }
}

class _PairCode extends CustomPainter {
  _PairCode(this.payload)
    : image = QrImage(
        QrCode.fromData(
          data: payload,
          errorCorrectLevel: QrErrorCorrectLevel.M,
        ),
      );
  final String payload;
  final QrImage image;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..isAntiAlias = false
      ..color = Colors.white;
    canvas.drawRect(Offset.zero & size, paint);
    final count = image.moduleCount;
    final step = size.shortestSide / (count + 8);
    paint.color = Colors.black;
    for (var y = 0; y < count; y++) {
      for (var x = 0; x < count; x++) {
        if (image.isDark(y, x)) {
          canvas.drawRect(
            Rect.fromLTWH((x + 4) * step, (y + 4) * step, step, step),
            paint,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(_PairCode oldDelegate) => payload != oldDelegate.payload;
}
