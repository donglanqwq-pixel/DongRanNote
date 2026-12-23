part of 'note_sync_panel.dart';

String _recentConnection(DateTime timestamp, {bool seconds = false}) {
  final time = timestamp.toLocal();
  final now = DateTime.now();
  final yesterday = DateTime(now.year, now.month, now.day - 1);
  final day = DateUtils.isSameDay(time, now)
      ? '今天'
      : DateUtils.isSameDay(time, yesterday)
      ? '昨天'
      : dateLabel(time);
  String two(int n) => n.toString().padLeft(2, '0');
  return '最近连接 $day ${two(time.hour)}:${two(time.minute)}'
      '${seconds ? ':${two(time.second)}' : ''}';
}

String _deviceContext(
  NoteSyncController controller,
  NoteSyncDevice device,
  DateTime? time, {
  bool removed = false,
  bool seconds = false,
}) => [
  if (controller.platformFor(device).isNotEmpty) controller.platformFor(device),
  if (removed) '本地移除',
  if (time != null) _recentConnection(time, seconds: seconds),
].join(' · ');

/// The center's login list includes offline installations, including ones
/// removed from this library. Never build it from discovery or sync targets.
class _AccountSection extends StatefulWidget {
  const _AccountSection({
    super.key,
    required this.controller,
    required this.refresh,
    required this.onLoaded,
  });

  final NoteSyncController controller;
  final int refresh;
  final ValueChanged<NoteSyncAccount> onLoaded;

  @override
  State<_AccountSection> createState() => _AccountSectionState();
}

class _AccountSectionState extends State<_AccountSection> {
  NoteSyncAccount? _account;
  String? _error;
  bool _expanded = false;
  bool _loading = false;
  bool _revoking = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(_AccountSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.refresh != widget.refresh && !_revoking) unawaited(_load());
  }

  Future<void> _load() async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final account = await widget.controller.accountAuthorizations();
      if (mounted) {
        _account = account;
        widget.onLoaded(account);
      }
    } catch (error) {
      _error = error is StateError ? error.message : '无法获取账号';
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  bool _isCurrent(NoteAppAuthorization entry) =>
      entry.current ||
      entry.device.installationId == widget.controller.installationId;

  bool _isRemoved(NoteAppAuthorization entry) => widget
      .controller
      .removedDevices
      .any((device) => device.route == entry.device.route);

  // Compare exactly what the user can see, excluding the local installation.
  String _visibleIdentity(NoteAppAuthorization entry, {bool seconds = false}) =>
      [
        widget.controller.labelFor(entry.device),
        _deviceContext(
          widget.controller,
          entry.device,
          null,
          removed: _isRemoved(entry),
        ),
        if (!entry.canRevoke) '需先转交管理权',
        if (entry.lastActiveAt != null)
          _recentConnection(entry.lastActiveAt!, seconds: seconds),
      ].join(' · ');

  bool _needsSeconds(NoteSyncAccount account, NoteAppAuthorization entry) =>
      !_isCurrent(entry) &&
      account.installations.any(
        (other) =>
            !identical(other, entry) &&
            !_isCurrent(other) &&
            _visibleIdentity(other) == _visibleIdentity(entry),
      );

  bool _isAmbiguous(NoteSyncAccount account, NoteAppAuthorization entry) {
    if (!_needsSeconds(account, entry)) return false;
    return account.installations.any(
      (other) =>
          !identical(other, entry) &&
          !_isCurrent(other) &&
          _visibleIdentity(other, seconds: true) ==
              _visibleIdentity(entry, seconds: true),
    );
  }

  Future<void> _revoke(
    NoteSyncAccount account,
    NoteAppAuthorization entry,
  ) async {
    final controller = widget.controller;
    final device = entry.device;
    final pending = controller.pendingTargets
        .where((row) => row.target.route == device.route)
        .firstOrNull;
    final count = pending?.queuedBatchIds.length ?? 0;
    final removed = controller.removedDevices.any(
      (d) => d.route == device.route,
    );
    if (_isAmbiguous(account, entry)) {
      final choice = await showNoteDialog<String>(
        context: context,
        builder: (dialogContext) => NoteDialog(
          title: '这些授权暂时无法区分',
          content: const Text('在要保留的设备上打开同步页，再回来刷新。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, 'refresh'),
              child: const Text('刷新'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, 'continue'),
              child: const Text('继续确认'),
            ),
          ],
        ),
      );
      if (!mounted) return;
      if (choice == 'refresh') {
        await _load();
        return; // A refreshed list always requires a new explicit selection.
      }
      if (choice != 'continue') return;
    }
    final confirmed = await confirmAction(
      context,
      '撤销「${controller.labelFor(device)}」的授权？',
      [
        '账号：${account.username}',
        _deviceContext(
          controller,
          device,
          entry.lastActiveAt,
          removed: removed,
          seconds: _needsSeconds(account, entry),
        ),
        '仅此安装退出冬冉 Note，保留笔记，不影响其他应用。',
        if (!removed || count > 0)
          '本机同时移除该设备并撤回写入${count > 0 ? '，取消 $count 项待发' : ''}。',
      ].where((line) => line.isNotEmpty).join('\n'),
      action: '撤销',
      destructive: true,
    );
    if (!mounted || !confirmed || _revoking) return;
    if (_loading || _account != account) {
      setState(() => _error = '授权已刷新，请重新选择');
      return;
    }
    setState(() {
      _revoking = true;
      _error = null;
    });
    try {
      await controller.revokeAppAuthorization(account, entry, pending: pending);
      if (!mounted) return;
      // A failed follow-up read cannot bring back a successful revocation.
      _account = NoteSyncAccount(
        username: account.username,
        session: account.session,
        installations: account.installations.where((e) => e != entry).toList(),
      );
      widget.onLoaded(_account!);
      showNotice(context, '已撤销授权');
      await _load();
    } catch (error) {
      _error = error is StateError ? error.message : '撤销未完成，请刷新后重试';
    } finally {
      if (mounted) setState(() => _revoking = false);
    }
  }

  Widget _installation(NoteSyncAccount account, NoteAppAuthorization entry) {
    final device = entry.device;
    final controller = widget.controller;
    final removed = controller.removedDevices.any(
      (d) => d.route == device.route,
    );
    final current =
        entry.current || device.installationId == controller.installationId;
    final style = Theme.of(context).textTheme.bodyMedium;
    final muted = style?.copyWith(
      color: NoteGlassSurface.secondaryForegroundOf(context),
    );
    final platform = controller.platformFor(device);
    return Padding(
      key: ValueKey(device.installationId),
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          Icon(_platformIcon(device.platform), size: 18),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 4,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 2,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      controller.labelFor(device),
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    if (platform.isNotEmpty) Text(platform, style: muted),
                    if (removed) Text('本地移除', style: muted),
                  ],
                ),
                if (!current && entry.lastActiveAt != null)
                  Text(
                    _recentConnection(
                      entry.lastActiveAt!,
                      seconds: _needsSeconds(account, entry),
                    ),
                    style: muted,
                  ),
                if (!current && !entry.canRevoke) Text('需先转交管理权', style: muted),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (current)
            Text(
              '本机',
              style: style?.copyWith(
                color: NoteGlassSurface.accentOf(context),
                fontWeight: FontWeight.w600,
              ),
            )
          else if (entry.canRevoke)
            TextButton(
              key: ValueKey(('note-revoke-app', device.installationId)),
              style: noteDestructiveButtonStyleFor(context).copyWith(
                minimumSize: const WidgetStatePropertyAll(Size(44, 44)),
              ),
              onPressed: _revoking || _loading || controller.busy
                  ? null
                  : () => _revoke(account, entry),
              child: const Text('撤销授权'),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final account = _account;
    final entries = account?.installations.toList() ?? [];
    entries.sort((a, b) {
      if (a.current != b.current) return a.current ? -1 : 1;
      final left = a.lastActiveAt;
      final right = b.lastActiveAt;
      if (left != null && right != null) return right.compareTo(left);
      if (left != right) return left == null ? 1 : -1;
      return b.createdAt.compareTo(a.createdAt);
    });
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Icon(LucideIcons.userRound, size: 18, semanticLabel: '当前账号'),
            const SizedBox(width: 8),
            Expanded(
              child: Text(account?.username ?? (_loading ? '读取账号…' : '账号')),
            ),
            if (account != null)
              TextButton.icon(
                key: const ValueKey('note-account-toggle'),
                style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
                onPressed: () => setState(() => _expanded = !_expanded),
                icon: Icon(
                  _expanded ? LucideIcons.chevronUp : LucideIcons.chevronDown,
                  size: 18,
                ),
                label: const Text('管理授权'),
              )
            else
              const SizedBox(height: 44),
          ],
        ),
        if (_error case final message?)
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            children: [
              Text(
                message,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
              TextButton(onPressed: _load, child: const Text('刷新')),
            ],
          ),
        NotePresence(
          visible: _expanded && account != null,
          axis: Axis.vertical,
          alignment: Alignment.topLeft,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (account != null)
                for (final entry in entries) ...[
                  const Divider(height: 1),
                  _installation(account, entry),
                ],
              const Divider(height: 12),
            ],
          ),
        ),
      ],
    );
  }
}
