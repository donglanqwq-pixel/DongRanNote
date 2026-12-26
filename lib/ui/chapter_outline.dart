import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../core/editor_controller.dart';
import '../core/models.dart';
import 'common.dart';
import 'menu_motion.dart';
import 'note_dialog.dart';
import 'note_dialog_route.dart';
import 'note_menu.dart';
import 'toolbar_popover.dart';

class ChapterOutline extends StatefulWidget {
  const ChapterOutline({
    super.key,
    required this.editor,
    required this.pageIds,
    required this.beforeEdit,
    required this.onOpen,
  });
  final EditorController editor;
  final List<String> pageIds;
  final Future<bool> Function() beforeEdit;
  final ValueChanged<String> onOpen;

  @override
  State<ChapterOutline> createState() => _ChapterOutlineState();
}

class _ChapterOutlineState extends State<ChapterOutline> {
  final _collapsed = <String>{};
  bool _editing = false;
  String? _openedId;

  // Imported outlines often have several headings on one page.
  String? _activeChapter() {
    String? first;
    bool visit(List<NoteChapter> nodes) {
      for (final node in nodes) {
        if (node.pageId == widget.editor.page.id) {
          first ??= node.id;
          if (_openedId == null || node.id == _openedId) return true;
        }
        if (!_collapsed.contains(node.id) && visit(node.children)) return true;
      }
      return false;
    }

    return visit(widget.editor.notebook.chapters) ? _openedId ?? first : first;
  }

  Future<void> _perform(FutureOr<void> Function() action) async {
    if (_editing) return;
    _editing = true;
    try {
      if (!await widget.beforeEdit() || !mounted) return;
      await action();
    } catch (error) {
      if (mounted) showNotice(context, '章节修改失败：$error');
    } finally {
      _editing = false;
    }
  }

  Future<void> _add({String? parentId}) => _perform(() async {
    final pageId = widget.editor.page.id;
    final title = await requestText(
      context,
      parentId == null ? '添加章节' : '添加子章节',
    );
    if (!mounted || title == null) return;
    widget.editor.addChapter(title: title, pageId: pageId, parentId: parentId);
    if (parentId != null) setState(() => _collapsed.remove(parentId));
  });

  Future<void> _rename(NoteChapter chapter) => _perform(() async {
    final title = await requestText(context, '重命名章节', value: chapter.title);
    if (mounted && title != null) {
      widget.editor.renameChapter(chapter.id, title);
    }
  });

  Future<void> _move(NoteChapter chapter) => _perform(() async {
    final excluded = <String>{};
    void exclude(NoteChapter node) {
      excluded.add(node.id);
      for (final child in node.children) {
        exclude(child);
      }
    }

    exclude(chapter);
    final destinations = <(String, String)>[('', '顶层')];
    void visit(List<NoteChapter> nodes, String path) {
      for (final node in nodes) {
        if (excluded.contains(node.id)) continue;
        final label = path.isEmpty ? node.title : '$path / ${node.title}';
        destinations.add((node.id, label));
        visit(node.children, label);
      }
    }

    visit(widget.editor.notebook.chapters, '');
    final parent = await showNoteDialog<String>(
      context: context,
      builder: (dialogContext) => NoteDialog(
        title: '移动章节',
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final destination in destinations)
              ListTile(
                title: Text(destination.$2),
                onTap: () => closeToolbarPopover(dialogContext, destination.$1),
              ),
          ],
        ),
      ),
    );
    if (!mounted || parent == null) return;
    widget.editor.moveChapter(
      chapter.id,
      parentId: parent.isEmpty ? null : parent,
    );
    setState(() => _collapsed.remove(parent));
  });

  Widget _node(
    NoteChapter chapter,
    String? parentId,
    int index,
    int siblings,
    int depth,
    Map<String, int> pageIndices,
    String? active,
  ) {
    final page = pageIndices[chapter.pageId] ?? -1;
    final selected = active == chapter.id;
    final accent = NoteGlassSurface.accentOf(context);
    return Column(
      key: ValueKey('chapter-${chapter.id}'),
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: selected ? accent.withValues(alpha: .14) : null,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Padding(
              padding: EdgeInsets.only(
                left: math.min(depth * 16.0, 48),
                right: 2,
              ),
              child: Row(
                children: [
                  if (chapter.children.isNotEmpty)
                    IconButton(
                      tooltip: _collapsed.contains(chapter.id)
                          ? '展开 ${chapter.title}'
                          : '收起 ${chapter.title}',
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints.tightFor(
                        width: 44,
                        height: 44,
                      ),
                      onPressed: () => setState(() {
                        if (!_collapsed.remove(chapter.id)) {
                          _collapsed.add(chapter.id);
                        }
                      }),
                      icon: Icon(
                        _collapsed.contains(chapter.id)
                            ? LucideIcons.chevronRight
                            : LucideIcons.chevronDown,
                        size: 18,
                      ),
                    )
                  else
                    SizedBox(width: depth == 0 ? 10 : 40),
                  Expanded(
                    child: TextButton(
                      key: ValueKey('chapter-open-${chapter.id}'),
                      style: TextButton.styleFrom(
                        minimumSize: const Size(44, 44),
                        foregroundColor: selected
                            ? NoteGlassSurface.accentForegroundOf(context)
                            : NoteGlassSurface.foregroundOf(context),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 4,
                          vertical: 8,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                      onPressed: page < 0
                          ? null
                          : () {
                              setState(() => _openedId = chapter.id);
                              widget.onOpen(chapter.pageId);
                            },
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              chapter.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontWeight: depth == 0
                                    ? FontWeight.w600
                                    : FontWeight.normal,
                              ),
                            ),
                          ),
                          if (page >= 0) ...[
                            const SizedBox(width: 8),
                            Text(
                              '${page + 1}',
                              semanticsLabel: '第 ${page + 1} 页',
                              style: TextStyle(
                                fontSize: 14,
                                color: NoteGlassSurface.secondaryForegroundOf(
                                  context,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  NoteMenuButton<String>(
                    key: ValueKey('chapter-menu-${chapter.id}'),
                    tooltip: '${chapter.title} 操作',
                    icon: const Icon(LucideIcons.ellipsis, size: 20),
                    itemBuilder: (context) => [
                      const PopupMenuItem(value: 'rename', child: Text('重命名')),
                      const PopupMenuItem(value: 'child', child: Text('添加子章节')),
                      PopupMenuItem(
                        value: 'up',
                        enabled: index > 0,
                        child: const Text('上移'),
                      ),
                      PopupMenuItem(
                        value: 'down',
                        enabled: index + 1 < siblings,
                        child: const Text('下移'),
                      ),
                      const PopupMenuItem(value: 'move', child: Text('移动到')),
                      PopupMenuItem(
                        value: 'delete',
                        child: Text(
                          '删除章节',
                          style: TextStyle(
                            color: noteDestructiveColorFor(context),
                          ),
                        ),
                      ),
                    ],
                    onSelected: (action) {
                      switch (action) {
                        case 'rename':
                          unawaited(_rename(chapter));
                        case 'child':
                          unawaited(_add(parentId: chapter.id));
                        case 'move':
                          unawaited(_move(chapter));
                        case 'up':
                          unawaited(
                            _perform(
                              () => widget.editor.moveChapter(
                                chapter.id,
                                parentId: parentId,
                                index: index - 1,
                              ),
                            ),
                          );
                        case 'down':
                          unawaited(
                            _perform(
                              () => widget.editor.moveChapter(
                                chapter.id,
                                parentId: parentId,
                                index: index + 1,
                              ),
                            ),
                          );
                        case 'delete':
                          unawaited(
                            _perform(
                              () => widget.editor.deleteChapter(chapter.id),
                            ),
                          );
                      }
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
        if (chapter.children.isNotEmpty)
          NotePresence(
            visible: !_collapsed.contains(chapter.id),
            axis: Axis.vertical,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < chapter.children.length; i++)
                  _node(
                    chapter.children[i],
                    chapter.id,
                    i,
                    chapter.children.length,
                    depth + 1,
                    pageIndices,
                    active,
                  ),
              ],
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: widget.editor,
    builder: (context, _) {
      final active = _activeChapter();
      final pageIndices = {
        for (var i = 0; i < widget.pageIds.length; i++) widget.pageIds[i]: i,
      };
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextButton.icon(
            key: const ValueKey('add-chapter'),
            onPressed: _add,
            icon: const Icon(LucideIcons.listPlus, size: 20),
            label: const Text('添加章节'),
            style: TextButton.styleFrom(
              alignment: Alignment.centerLeft,
              minimumSize: const Size(44, 44),
            ),
          ),
          for (var i = 0; i < widget.editor.notebook.chapters.length; i++)
            _node(
              widget.editor.notebook.chapters[i],
              null,
              i,
              widget.editor.notebook.chapters.length,
              0,
              pageIndices,
              active,
            ),
        ],
      );
    },
  );
}
