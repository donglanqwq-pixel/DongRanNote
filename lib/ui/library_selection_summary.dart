import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'library_controls.dart';
import 'menu_motion.dart';

class LibrarySelectionSummary extends StatelessWidget {
  const LibrarySelectionSummary({
    super.key,
    required this.notes,
    required this.folders,
  });

  final int notes, folders;

  Widget _count(IconData icon, int count, bool phone) => NotePresence(
    visible: count > 0,
    axis: Axis.horizontal,
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 18),
        SizedBox(width: phone ? 3 : 6),
        AnimatedSize(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeInOutCubic,
          alignment: Alignment.centerLeft,
          child: NoteContentTransition(
            layoutBuilder: (current, previous) => Stack(
              alignment: Alignment.centerLeft,
              clipBehavior: Clip.none,
              children: [
                for (final old in previous)
                  Positioned.fill(
                    child: Align(alignment: Alignment.centerLeft, child: old),
                  ),
                ?current,
              ],
            ),
            child: Text('$count', key: ValueKey(count)),
          ),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final phone = LibraryControls.phone(context);
    return NotePresence(
      visible: notes > 0 || folders > 0,
      axis: Axis.horizontal,
      child: Padding(
        padding: EdgeInsets.only(right: phone ? 4 : 12),
        child: Semantics(
          label: [
            if (notes > 0) '已选 $notes 本笔记',
            if (folders > 0) '已选 $folders 个文件夹',
          ].join('，'),
          excludeSemantics: true,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _count(LucideIcons.fileText, notes, phone),
              NotePresence(
                visible: notes > 0 && folders > 0,
                axis: Axis.horizontal,
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: phone ? 4 : 8),
                  child: const Text('·'),
                ),
              ),
              _count(LucideIcons.folder, folders, phone),
            ],
          ),
        ),
      ),
    );
  }
}
