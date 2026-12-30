part of 'note_sync_panel.dart';

class _LibraryExchangeSection extends StatefulWidget {
  const _LibraryExchangeSection({super.key, required this.controller});

  final NoteSyncController controller;

  @override
  State<_LibraryExchangeSection> createState() =>
      _LibraryExchangeSectionState();
}

class _LibraryExchangeSectionState extends State<_LibraryExchangeSection> {
  final _pending = <(String, String, String, String)>{};
  final _errors = <(String, String, String, String), String>{};

  List<NoteSyncDevice> _sameLabels(NoteSyncDevice device) => widget
      .controller
      .devices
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
          '开启笔记同步？',
          '${_deviceLabel(device)}\n'
              '两端均开启后，允许双向修改本机笔记库；同页冲突保留双方。',
          action: '开启同步',
        );
        if (!confirmed || !mounted) return;
      }
      if (!mounted ||
          !controller.registered ||
          controller.installationId != owner ||
          !controller.devices.any((entry) => entry.route == route)) {
        return;
      }
      await controller.setLibraryExchange(device, enabled);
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
    final state = controller.exchangeState(device);
    final pending = _pending.contains(device.route);
    final label = switch (state) {
      NoteExchangeState.off => '未开启',
      NoteExchangeState.waiting => '等待对端',
      NoteExchangeState.exchanging => '正在同步',
      NoteExchangeState.connected => '已连接',
      NoteExchangeState.conflict => '存在冲突',
      NoteExchangeState.failed => '同步异常',
    };
    final error = _errors[device.route];
    return Padding(
      key: ValueKey(('note-exchange-device', device.route)),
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
            label: '与${_deviceLabel(device)}同步笔记',
            child: Switch(
              key: ValueKey(('note-exchange-toggle', device.route)),
              value: state != NoteExchangeState.off,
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
      const PreferenceHeading('笔记同步'),
      PreferenceGroup(
        children: [
          if (widget.controller.devices.isEmpty)
            const Padding(
              padding: EdgeInsets.all(14),
              child: Text('暂无其他 Note 设备'),
            )
          else
            for (final device in widget.controller.devices) _device(device),
        ],
      ),
    ],
  );
}
