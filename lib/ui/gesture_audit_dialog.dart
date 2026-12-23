import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../core/gesture_audit.dart';
import '../data/library_repository.dart';
import 'common.dart';
import 'note_menu.dart' show noteDestructiveButtonStyleFor;
import 'note_dialog.dart';
import 'note_dialog_route.dart';

Future<void> showGestureAuditDialog(
  BuildContext context,
  LibraryRepository repository, {
  GestureAudit? recorder,
}) => showNoteDialog<void>(
  context: context,
  builder: (_) => _GestureAuditDialog(
    repository: repository,
    recorder: recorder ?? GestureAudit.instance,
  ),
);

class _GestureAuditDialog extends StatefulWidget {
  const _GestureAuditDialog({required this.repository, required this.recorder});
  final LibraryRepository repository;
  final GestureAudit recorder;
  @override
  State<_GestureAuditDialog> createState() => _GestureAuditDialogState();
}

class _GestureAuditDialogState extends State<_GestureAuditDialog> {
  bool busy = false;
  GestureAudit get audit => widget.recorder;
  @override
  void initState() {
    super.initState();
    audit.setEnabled(
      widget.repository.settings['gestureAuditEnabled'] != false,
    );
  }

  Future<void> toggle(bool value) async {
    setState(() => busy = true);
    try {
      await widget.repository.saveSettings({
        ...widget.repository.settings,
        'gestureAuditEnabled': value,
      });
      audit.setEnabled(value);
    } catch (_) {
      if (mounted) showNotice(context, '设置未保存，请重试。');
    }
    if (mounted) setState(() => busy = false);
  }

  Future<void> export() async {
    setState(() => busy = true);
    try {
      final bytes = audit.exportBytes();
      final saved = await FilePicker.platform.saveFile(
        fileName: 'DongRanNote-touch-debug.json',
        bytes: bytes,
        type: FileType.custom,
        allowedExtensions: ['json'],
      );
      if (mounted && saved != null) showNotice(context, '调试数据已导出。');
    } catch (_) {
      if (mounted) showNotice(context, '导出失败，请重试。');
    }
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) => NoteDialog(
    width: 400,
    title: '触控调试',
    content: SizedBox(
      width: 360,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: const Text('记录手势'),
              value: audit.enabled,
              onChanged: busy ? null : toggle,
            ),
            const Text('默认开启，仅存内存。含导航坐标、落笔收尾计数、擦除计数与耗时；不含笔迹正文，不上传。'),
            const SizedBox(height: 12),
            Text(
              '保留最近 ${audit.capacity} 条；当前 ${audit.count} 条，已覆盖 ${audit.dropped} 条。',
            ),
            const SizedBox(height: 12),
            const Text('清空 → 操作 → 导出。文件含触控坐标，请谨慎分享。关闭记录即清空。'),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        style: noteDestructiveButtonStyleFor(context),
        onPressed: busy
            ? null
            : () {
                audit.clear();
                setState(() {});
              },
        child: const Text('清空'),
      ),
      TextButton(
        onPressed: busy ? null : () => Navigator.pop(context),
        child: const Text('关闭'),
      ),
      FilledButton(
        onPressed: busy || audit.count == 0 ? null : export,
        child: const Text('导出 JSON'),
      ),
    ],
  );
}
