part of 'note_sync_panel.dart';

class _LibraryExchangeSection extends StatefulWidget {
  const _LibraryExchangeSection({
    super.key,
    required this.controller,
    this.imageRelay = false,
    this.refresh = 0,
  });

  final NoteSyncController controller;
  final bool imageRelay;
  final int refresh;

  @override
  State<_LibraryExchangeSection> createState() =>
      _LibraryExchangeSectionState();
}

class _LibraryExchangeSectionState extends State<_LibraryExchangeSection> {
  final _pending = <(String, String, String, String)>{};
  final _errors = <(String, String, String, String), String>{};

  List<NoteSyncDevice> get _devices => widget.imageRelay
      ? widget.controller.imageRelayDevices
      : widget.controller.devices;

  String? get _relayError {
    if (!widget.imageRelay) return null;
    final error = widget.controller.imageRelayError;
    return error == null || error.trim().isEmpty ? null : error;
  }

  @override
  void didUpdateWidget(_LibraryExchangeSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.refresh != widget.refresh) _errors.clear();
  }

  List<NoteSyncDevice> _sameLabels(NoteSyncDevice device) => _devices
      .where(
        (other) =>
            widget.controller.describeDevice(other) ==
            widget.controller.describeDevice(device),
      )
      .toList();

  String _deviceLabel(NoteSyncDevice device) {
    final controller = widget.controller;
    final peers = _sameLabels(device);
    final label = controller.describeDevice(device);
    if (peers.length < 2) return label;
    final id = device.installationId;
    var length = id.length < 6 ? id.length : 6;
    String shortId(String value) =>
        value.substring(0, value.length < length ? value.length : length);
    while (length < id.length &&
        peers.any(
          (other) =>
              other.installationId != id &&
              shortId(other.installationId) == shortId(id),
        )) {
      length++;
    }
    return '$label · 安装 ${shortId(id)}';
  }

  Future<void> _setEnabled(NoteSyncDevice device, bool enabled) async {
    final controller = widget.controller;
    final owner = controller.installationId;
    final route = device.route;
    if (_pending.contains(route)) return;
    setState(() {
      _pending.add(route);
      _errors.remove(route);
    });
    try {
      if (enabled) {
        final confirmed = await confirmAction(
          context,
          widget.imageRelay ? '允许图片接力邀请？' : '开启笔记同步？',
          '${_deviceLabel(device)}\n'
          '${widget.imageRelay ? '允许此 GlobalSend 安装邀请编辑图片或选取一页，每次仍需确认；不会授予笔记库访问权限。' : '两端均开启后，允许双向修改本机笔记库；同页冲突保留双方。'}',
          action: widget.imageRelay ? '允许邀请' : '开启同步',
        );
        if (!confirmed || !mounted) return;
      }
      if (!mounted ||
          !controller.registered ||
          controller.installationId != owner ||
          (widget.imageRelay && !controller.supportsImageRelay) ||
          !_devices.any((entry) => entry.route == route)) {
        return;
      }
      if (widget.imageRelay) {
        await controller.setImageRelay(device, enabled);
      } else {
        await controller.setLibraryExchange(device, enabled);
      }
    } catch (error) {
      if (mounted && controller.installationId == owner) {
        _errors[route] = error is StateError ? error.message : '设置未完成，请重试';
      }
    } finally {
      if (mounted) setState(() => _pending.remove(route));
    }
  }

  Widget _device(NoteSyncDevice device) {
    final controller = widget.controller;
    final state = widget.imageRelay ? null : controller.exchangeState(device);
    final enabled = widget.imageRelay
        ? controller.imageRelayEnabled(device)
        : state != NoteExchangeState.off;
    final pending = _pending.contains(device.route);
    final label = switch (state) {
      NoteExchangeState.off => '未开启',
      NoteExchangeState.waiting => '等待对端',
      NoteExchangeState.exchanging => '正在同步',
      NoteExchangeState.connected => '已连接',
      NoteExchangeState.conflict => '存在冲突',
      NoteExchangeState.failed => '同步异常',
      null => enabled ? '允许邀请' : '未开启',
    };
    final error = _errors[device.route];
    return Padding(
      key: ValueKey((
        widget.imageRelay ? 'note-image-relay-device' : 'note-exchange-device',
        device.route,
      )),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        children: [
          Icon(noteDeviceIcon(device.platform), size: 20),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 4,
              children: [
                Text(_deviceLabel(device)),
                Text(
                  pending ? '正在设置…' : label,
                  style: TextStyle(
                    color: NoteGlassSurface.secondaryForegroundOf(context),
                  ),
                ),
                if (error != null)
                  Text(
                    error,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Semantics(
            label: widget.imageRelay
                ? '允许${_deviceLabel(device)}的 GlobalSend 图片接力邀请'
                : '与${_deviceLabel(device)}同步笔记',
            child: Switch(
              key: ValueKey((
                widget.imageRelay
                    ? 'note-image-relay-toggle'
                    : 'note-exchange-toggle',
                device.route,
              )),
              value: enabled,
              onChanged: pending ? null : (value) => _setEnabled(device, value),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      PreferenceHeading(widget.imageRelay ? '图片接力' : '笔记同步'),
      PreferenceGroup(
        children: [
          if (_devices.isEmpty)
            Padding(
              padding: const EdgeInsets.all(14),
              child: Text(
                widget.imageRelay ? '暂无已授权的 GlobalSend 安装' : '暂无其他 Note 设备',
              ),
            )
          else
            for (final device in _devices) _device(device),
          if (_relayError case final error?)
            Padding(
              padding: const EdgeInsets.all(14),
              child: Text(
                error,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
        ],
      ),
    ],
  );
}
