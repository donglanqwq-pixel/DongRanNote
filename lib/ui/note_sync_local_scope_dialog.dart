import 'package:material_ui/material_ui.dart';

import '../platform/note_sync_controller.dart';
import 'menu_motion.dart';
import 'note_dialog.dart';
import 'note_menu.dart' show NoteGlassSurface;

class NoteSyncLocalScopeDialog extends StatefulWidget {
  const NoteSyncLocalScopeDialog({super.key, required this.controller});
  final NoteSyncController controller;
  @override
  State<NoteSyncLocalScopeDialog> createState() =>
      _NoteSyncLocalScopeDialogState();
}

class _NoteSyncLocalScopeDialogState extends State<NoteSyncLocalScopeDialog> {
  NoteSyncLocalScope? _scope;
  List<NoteSyncLocalApp> _apps = [];
  final _selected = <String>{};
  bool _busy = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final trusted = await widget.controller.localTrustedApps();
      final scope = await widget.controller.localEnrollmentScope();
      if (!mounted) return;
      setState(() {
        _scope = scope;
        // Keep previously approved identities even if a release is no longer
        // offered by the current publisher list. Only the user removes them.
        _apps = {
          for (final app in scope.apps) app.key: app,
          for (final app in trusted) app.key: app,
        }.values.toList();
        _selected
          ..clear()
          ..addAll(scope.apps.map((app) => app.key));
      });
    } catch (_) {
      if (mounted) setState(() => _error = '无法读取同机可信范围，请重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.controller.setLocalEnrollmentScope(
        _scope!,
        _apps.where((app) => _selected.contains(app.key)).toList(),
      );
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (mounted) setState(() => _error = '可信范围未保存，请重新读取后重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final foreground = NoteGlassSurface.foregroundOf(context);
    return PopScope(
      canPop: !_busy,
      child: NoteDialog(
        title: '同机可信应用',
        width: 560,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('允许所选应用关联本设备，各应用保留独立的笔记读写权限。'),
            const SizedBox(height: 12),
            NotePresence(
              visible: _busy,
              axis: Axis.vertical,
              child: const LinearProgressIndicator(),
            ),
            NotePresence(
              key: const ValueKey('note-sync-local-apps-presence'),
              visible: _scope != null,
              axis: Axis.vertical,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final app in _apps)
                    Semantics(
                      checked: _selected.contains(app.key),
                      enabled: !_busy,
                      label: [
                        app.name ?? app.applicationId,
                        if (app.name != null) app.applicationId,
                        'SHA-256 ${app.apkSignerSha256}',
                      ].join('，'),
                      button: true,
                      onTap: _busy
                          ? null
                          : () => setState(() {
                              if (!_selected.add(app.key)) {
                                _selected.remove(app.key);
                              }
                            }),
                      child: ExcludeSemantics(
                        child: TextButton(
                          key: ValueKey(('note-sync-local-app', app.key)),
                          style: TextButton.styleFrom(
                            foregroundColor: foreground,
                            padding: const EdgeInsets.symmetric(
                              vertical: 12,
                              horizontal: 4,
                            ),
                            minimumSize: const Size(44, 44),
                          ),
                          onPressed: _busy
                              ? null
                              : () => setState(() {
                                  if (!_selected.add(app.key)) {
                                    _selected.remove(app.key);
                                  }
                                }),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              IgnorePointer(
                                child: ExcludeFocus(
                                  child: SizedBox(
                                    width: 28,
                                    child: Checkbox(
                                      value: _selected.contains(app.key),
                                      activeColor: NoteGlassSurface.accentOf(
                                        context,
                                      ),
                                      checkColor: Colors.white,
                                      materialTapTargetSize:
                                          MaterialTapTargetSize.shrinkWrap,
                                      onChanged: _busy ? null : (_) {},
                                    ),
                                  ),
                                ),
                              ),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      app.name ?? app.applicationId,
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodyLarge,
                                    ),
                                    if (app.name != null)
                                      Text(
                                        app.applicationId,
                                        style: Theme.of(context)
                                            .textTheme
                                            .bodyMedium,
                                      ),
                                    const SizedBox(height: 4),
                                    Text(
                                      'SHA-256 ${app.apkSignerSha256}',
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodyMedium,
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            NotePresence(
              visible: _error != null,
              axis: Axis.vertical,
              child: Text(
                _error ?? '',
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: _busy ? null : () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          NotePresence(
            visible: _error != null,
            axis: Axis.horizontal,
            child: TextButton(
              onPressed: _busy ? null : _load,
              child: const Text('重新读取'),
            ),
          ),
          FilledButton(
            key: const ValueKey('note-sync-local-confirm'),
            onPressed: _busy || _scope == null || _error != null ? null : _save,
            child: const Text('确认可信范围'),
          ),
        ],
      ),
    );
  }
}
