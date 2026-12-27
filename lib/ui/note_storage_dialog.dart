import 'package:material_ui/material_ui.dart';

import '../data/library_repository.dart';
import '../platform/note_storage.dart';
import 'menu_motion.dart';
import 'common.dart';
import 'note_dialog.dart';
import 'note_dialog_route.dart';
import 'preference_group.dart';

Future<void> showNoteStorageDialog(
  BuildContext context,
  LibraryRepository repository,
) {
  return showNoteDialog<void>(
    context: context,
    builder: (_) => NoteStorageDialog(
      readUsage: () => readNoteStorage(repository),
      cleanup: () => cleanNoteStorage(repository),
    ),
  );
}

String _storageSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  var value = bytes.toDouble();
  const units = ['B', 'KiB', 'MiB', 'GiB', 'TiB'];
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  return '${value.toStringAsFixed(value >= 100 ? 0 : 1)} ${units[unit]}';
}

/// The callbacks keep this view independent of storage ownership.
class NoteStorageDialog extends StatefulWidget {
  const NoteStorageDialog({
    super.key,
    required this.readUsage,
    required this.cleanup,
  });

  final Future<NoteStorageUsage> Function() readUsage;
  final Future<NoteStorageCleanup> Function() cleanup;

  @override
  State<NoteStorageDialog> createState() => _NoteStorageDialogState();
}

class _NoteStorageDialogState extends State<NoteStorageDialog> {
  NoteStorageUsage? _usage;
  String? _error;
  String? _result;
  bool _loading = true;
  bool _cleaning = false;
  bool _confirming = false;

  @override
  void initState() {
    super.initState();
    _read();
  }

  Future<void> _read() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final usage = await widget.readUsage();
      if (mounted) setState(() => _usage = usage);
    } catch (_) {
      if (mounted) setState(() => _error = '存储统计未完成，请重试。');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _clean() async {
    if (_cleaning || _confirming || _loading) return;
    _confirming = true;
    final confirmed = await confirmAction(
      context,
      '清理缓存？',
      '仅清理可重建缓存。保留笔记、回收站、版本、发送记录和附件。',
      action: '清理缓存',
    );
    _confirming = false;
    if (!confirmed || !mounted) return;
    setState(() {
      _cleaning = true;
      _error = null;
      _result = null;
    });
    try {
      final result = await widget.cleanup();
      if (!mounted) return;
      setState(() {
        _result =
            '已释放 ${_storageSize(result.releasedBytes)}${result.incomplete ? '，部分缓存未能清理，可稍后重试。' : '。'}';
      });
      await _read();
    } catch (_) {
      if (mounted) setState(() => _error = '清理未完成，请重试。');
    } finally {
      if (mounted) setState(() => _cleaning = false);
    }
  }

  Widget _row(
    BuildContext context,
    String label,
    int bytes, {
    bool total = false,
  }) {
    final style = total
        ? Theme.of(context).textTheme.titleMedium
              ?.copyWith(fontWeight: FontWeight.w600)
        : null;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final stacked =
              constraints.maxWidth <
              260 * MediaQuery.textScalerOf(context).scale(1);
          final name = Text(label, style: style);
          final size = Text(_storageSize(bytes), style: style);
          return stacked
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    name,
                    const SizedBox(height: 4),
                    Align(alignment: Alignment.centerRight, child: size),
                  ],
                )
              : Row(
                  children: [
                    Expanded(child: name),
                    const SizedBox(width: 16),
                    size,
                  ],
                );
        },
      ),
    );
  }

  Widget _message(String? text) => NotePresence(
    visible: text != null,
    axis: Axis.vertical,
    alignment: Alignment.topLeft,
    child: Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Semantics(liveRegion: true, child: Text(text ?? '')),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final usage = _usage;
    final busy = _loading || _cleaning;
    final entries = usage == null
        ? <MapEntry<String, int>>[]
        : <String, int>{
            '笔记资料': usage.libraryBytes,
            '发送记录': usage.journalBytes,
            '发送附件': usage.attachmentBytes,
            '其余发送文件': usage.syncOtherBytes,
            '可重建缓存': usage.cacheBytes,
            '其他文件': usage.otherBytes,
          }.entries.where((entry) => entry.value > 0).toList();
    return NoteDialog(
      title: '存储明细',
      width: 460,
      content: AnimatedSize(
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeInOutCubic,
        alignment: Alignment.topCenter,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            NotePresence(
              visible: usage != null,
              axis: Axis.vertical,
              alignment: Alignment.topLeft,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (usage != null) ...[
                    _row(
                      context,
                      usage.incomplete ? '已统计' : '总占用',
                      usage.totalBytes,
                      total: true,
                    ),
                    if (entries.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      PreferenceGroup(
                        children: [
                          for (final entry in entries)
                            _row(context, entry.key, entry.value),
                        ],
                      ),
                    ],
                  ],
                ],
              ),
            ),
            _message(
              usage?.incomplete == true ? '部分项目未能统计，当前数值未包含这些项目。' : null,
            ),
            _message(busy ? (_cleaning ? '正在清理…' : '正在统计…') : null),
            const SizedBox(height: 12),
            const Text('平时自动回收超额的可重建缓存。'),
            _message(_result),
            _message(_error),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
        TextButton(
          onPressed: busy ? null : _read,
          child: Text(_error != null ? '重试统计' : '刷新'),
        ),
        FilledButton(
          onPressed: busy ? null : _clean,
          child: const Text('清理缓存'),
        ),
      ],
    );
  }
}
