import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../core/note_names.dart';
import 'note_dialog_route.dart';
import 'note_dialog.dart';

/// A richer creation dialog; unlike simple rename prompts it offers suggestions.
Future<String?> showNewNoteDialog(
  BuildContext context,
  Iterable<String> titles,
) {
  final existing = titles.toList(growable: false);
  return showNoteDialog<String>(
    context: context,
    builder: (_) => _NewNoteDialog(existing),
  );
}

class _NewNoteDialog extends StatefulWidget {
  const _NewNoteDialog(this.existing);
  final List<String> existing;
  @override
  State<_NewNoteDialog> createState() => _NewNoteDialogState();
}

class _NewNoteDialogState extends State<_NewNoteDialog> {
  final shownNames = <String>{};
  late int idea = widget.existing.length;
  late String suggested = nextName();
  late final controller = TextEditingController(text: suggested);
  String nextName() {
    final name = suggestNoteName([
      ...widget.existing,
      ...shownNames,
    ], start: idea++ % noteNameIdeas.length);
    shownNames.add(name);
    return name;
  }

  void submit() => Navigator.pop(
    context,
    controller.text.trim().isEmpty ? suggested : controller.text.trim(),
  );
  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => NoteDialog(
    title: '起个名字',
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          key: const ValueKey('new-note-name'),
          controller: controller,
          autofocus: true,
          maxLines: 1,
          onSubmitted: (_) => submit(),
          decoration: const InputDecoration(hintText: '笔记名称'),
        ),
        const SizedBox(height: 8),
        TextButton.icon(
          onPressed: () {
            suggested = nextName();
            controller.text = suggested;
            controller.selection = TextSelection.collapsed(
              offset: suggested.length,
            );
          },
          icon: const Icon(LucideIcons.refreshCw, size: 16),
          label: const Text('换一个'),
        ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(onPressed: submit, child: const Text('开始写')),
    ],
  );
}
