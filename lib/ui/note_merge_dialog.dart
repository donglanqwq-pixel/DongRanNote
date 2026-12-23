import 'dart:math' as math;

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../core/ink.dart';
import '../core/models.dart';
import '../data/library_repository.dart';
import '../data/media_service.dart';
import '../data/note_sync_merge.dart';
import '../data/note_sync_projection.dart';
import 'app_theme.dart';
import 'note_dialog_route.dart';
import 'note_merge_paper.dart';

Future<NoteSyncProjection?> showNoteMergeDialog(
  BuildContext context, {
  required LibraryRepository repository,
  required NoteMergePlan plan,
  required String title,
}) async {
  final media = MediaService(
    repository,
    readOriginal: (id) async => plan.readAsset(id),
  );
  try {
    return await showNoteDialog<NoteSyncProjection>(
      context: context,
      useSafeArea: false,
      builder: (_) => _MergeWorkspace(plan: plan, title: title, media: media),
    );
  } finally {
    media.dispose();
  }
}

class _MergeWorkspace extends StatefulWidget {
  const _MergeWorkspace({
    required this.plan,
    required this.title,
    required this.media,
  });

  final NoteMergePlan plan;
  final String title;
  final MediaService media;

  @override
  State<_MergeWorkspace> createState() => _MergeWorkspaceState();
}

enum _Version { local, remote, merged }

class _MergeWorkspaceState extends State<_MergeWorkspace> {
  NoteMergePlan get _plan => widget.plan;
  late final _pageIds = <String>{
    ..._plan.localPages.keys,
    ..._plan.remotePages.keys,
  }.toList();
  late final _numbers = {for (final (i, id) in _pageIds.indexed) id: i + 1};
  final _onPage = <String, List<NoteMergeConflict>>{};
  final _other = <NoteMergeConflict>[];
  final _choices = <String, NoteMergeChoice>{};
  final _whole = <String, NoteMergeChoice>{};
  final _items = ScrollController();
  late String _pageId;
  NoteMergeConflict? _selected;
  _Version _version = _Version.local;
  int _focus = 0;
  String? _error;
  Notebook? _result;
  int _previewIndex = 0;

  @override
  void initState() {
    super.initState();
    for (final issue in _plan.conflicts) {
      final id = issue.pageId;
      if (id == null) {
        _other.add(issue);
      } else {
        _onPage.putIfAbsent(id, () => []).add(issue);
      }
    }
    _openPage(
      _pageIds.firstWhere(_onPage.containsKey, orElse: () => _pageIds.first),
    );
    final deletion = _other
        .where((i) => i.key == 'metadata/deletedAt')
        .firstOrNull;
    if (deletion != null &&
        _plan.localInTrash &&
        _plan.remotePages.containsKey(_pageId)) {
      _version = _Version.remote;
    }
  }

  @override
  void dispose() {
    _items.dispose();
    super.dispose();
  }

  List<NoteMergeConflict> get _issues => _onPage[_pageId] ?? const [];
  bool _resolved(NoteMergeConflict issue) =>
      _whole.containsKey(issue.pageId) || _choices.containsKey(issue.key);
  List<NoteMergeConflict> get _pending =>
      _plan.conflicts.where((issue) => !_resolved(issue)).toList();
  bool get _haveBoth =>
      _plan.localPages.containsKey(_pageId) &&
      _plan.remotePages.containsKey(_pageId);

  void _openPage(String id) {
    _pageId = id;
    _selected = _issues.isEmpty ? _other.firstOrNull : null;
    _error = null;
    _focus++;
    if (!_plan.localPages.containsKey(id)) {
      _version = _Version.remote;
    } else if (_version == _Version.merged ||
        !_plan.remotePages.containsKey(id)) {
      _version = _Version.local;
    }
  }

  void _pick(NoteMergeConflict? issue) {
    setState(() {
      if (issue?.pageId case final id?) {
        if (id != _pageId) _openPage(id);
      }
      _selected = issue;
      _focus++;
      _error = null;
      if (issue != null && issue.pageId != null) {
        if (issue.localPage == null ||
            (issue.isObject && issue.localObject == null)) {
          _version = _Version.remote;
        } else if (issue.remotePage == null ||
            (issue.isObject && issue.remoteObject == null) ||
            _version == _Version.merged) {
          _version = _Version.local;
        }
      }
    });
    if (issue != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_items.hasClients) return;
        final index = _rows.indexOf(issue);
        if (index < 0) return;
        final position = _items.position;
        final size = _rowExtent(context, position.axis == Axis.horizontal);
        final start = index * size;
        final end = start + size;
        if (start >= position.pixels &&
            end <= position.pixels + position.viewportDimension) {
          return;
        }
        _items.animateTo(
          (start - (position.viewportDimension - size) / 2).clamp(
            0.0,
            position.maxScrollExtent,
          ),
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
        );
      });
    }
  }

  void _changed() {
    _result = null;
    _error = null;
    if (_version == _Version.merged) _version = _Version.local;
  }

  void _choosePage(NoteMergeChoice choice) => setState(() {
    _changed();
    _whole[_pageId] = choice;
    for (final issue in _issues) {
      _choices.remove(issue.key);
    }
    _selected = null;
    if (choice == NoteMergeChoice.local &&
        _plan.localPages.containsKey(_pageId)) {
      _version = _Version.local;
    } else if (choice == NoteMergeChoice.remote &&
        _plan.remotePages.containsKey(_pageId)) {
      _version = _Version.remote;
    }
  });

  void _chooseItem(
    NoteMergeConflict issue,
    NoteMergeChoice choice,
  ) => setState(() {
    _changed();
    // One exception turns the whole-page shortcut into editable per-item
    // choices. Preserve the other decisions instead of starting over.
    final whole = _whole.remove(issue.pageId);
    if (whole != null) {
      for (final other in _issues) {
        _choices[other.key] = whole == NoteMergeChoice.both && !other.allowBoth
            ? (other.localObject == null
                  ? NoteMergeChoice.remote
                  : NoteMergeChoice.local)
            : whole;
      }
    }
    _choices[issue.key] = choice;
    if (choice == NoteMergeChoice.local && issue.localPage != null) {
      _version = _Version.local;
    } else if (choice == NoteMergeChoice.remote && issue.remotePage != null) {
      _version = _Version.remote;
    }
  });

  void _combine() => setState(() {
    _changed();
    _whole.remove(_pageId);
    for (final issue in _issues.where((issue) => issue.oneSidedObject)) {
      _choices[issue.key] = issue.localObject != null
          ? NoteMergeChoice.local
          : NoteMergeChoice.remote;
    }
    _selected = null;
    if (_pending.isEmpty) _preview();
  });

  void _preview() {
    try {
      _result ??= _plan.preview(_choices, wholePages: _whole);
      _previewIndex = math.max(
        0,
        _result!.pages.indexWhere((p) => p.id == _pageId),
      );
      _version = _Version.merged;
      _selected = _issues.isEmpty ? _other.firstOrNull : null;
      _error = null;
    } on FormatException catch (e) {
      _error = e.message;
    } on StateError catch (e) {
      _error = e.message;
    }
  }

  void _confirm() {
    try {
      final result = _plan.resolve(_choices, wholePages: _whole);
      Navigator.of(context).pop(result);
    } on FormatException catch (e) {
      setState(() => _error = e.message);
    } on StateError catch (e) {
      setState(() => _error = e.message);
    }
  }

  void _next() {
    final pending = _pending;
    final pages = [
      ..._issues,
      ..._plan.conflicts.where((i) => i.pageId != _pageId),
    ];
    final current = _selected == null ? -1 : pages.indexOf(_selected!);
    final next = pages
        .skip(current + 1)
        .where((i) => !_resolved(i))
        .firstOrNull;
    _pick(next ?? pending.first);
  }

  List<NoteMergeConflict> get _rows => [..._issues, ..._other];

  NotePage? get _page {
    final issue = _selected;
    if (_version == _Version.merged) {
      return _result!.pages[_previewIndex];
    }
    if (_version == _Version.local) {
      return issue?.localPage ?? _plan.localPages[_pageId];
    }
    return issue?.remotePage ?? _plan.remotePages[_pageId];
  }

  Map<String, Rect> _regions(NotePage page) {
    final remote = _version == _Version.remote;
    final frames = <String, Rect>{};
    for (final item in _issues) {
      if (!item.isObject) continue;
      final first = remote ? item.remoteObject : item.localObject;
      // Only show an empty frame when deliberately comparing that location.
      if (first == null && item != _selected) continue;
      final other = remote ? item.localObject : item.remoteObject;
      final source = first == null
          ? (remote ? item.localPage : item.remotePage)
          : (remote ? item.remotePage : item.localPage);
      if (source == null || source.id != page.id) continue;
      final rect = inkSelectionBounds(first ?? other!);
      if (first == null && page.size != source.size) {
        frames[item.key] = Rect.fromLTRB(
          rect.left * page.width / source.width,
          rect.top * page.height / source.height,
          rect.right * page.width / source.width,
          rect.bottom * page.height / source.height,
        );
      } else {
        frames[item.key] = rect;
      }
    }
    return frames;
  }

  @override
  Widget build(BuildContext context) {
    final pending = _pending;
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, size) {
            final textScale = MediaQuery.textScalerOf(context).scale(16) / 16;
            final wide =
                size.maxWidth >= 760 ||
                (size.maxWidth >= 560 && size.maxHeight < 480);
            final side = math.min(
              size.maxWidth * .44,
              302.0 + 75 * (textScale - 1),
            );
            final canvas = Column(
              children: [
                _navigation(pending),
                Expanded(
                  child: ColoredBox(
                    color: colors.surfaceContainerHighest.withValues(alpha: .6),
                    child: _sheet(),
                  ),
                ),
              ],
            );
            return Column(
              children: [
                _header(pending),
                const Divider(height: 1),
                Expanded(
                  child: wide
                      ? Row(
                          children: [
                            Expanded(child: canvas),
                            const VerticalDivider(width: 1),
                            SizedBox(width: side, child: _inspector(true)),
                          ],
                        )
                      : Column(
                          children: [
                            Expanded(child: canvas),
                            ConstrainedBox(
                              constraints: BoxConstraints(
                                maxHeight: math.max(
                                  80,
                                  (size.maxHeight - 68) * .42,
                                ),
                              ),
                              child: _inspector(false),
                            ),
                          ],
                        ),
                ),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                    child: Text(_error!, style: TextStyle(color: colors.error)),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _header(List<NoteMergeConflict> pending) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 6, 12, 6),
      child: Row(
        children: [
          IconButton(
            tooltip: '取消',
            onPressed: () => Navigator.pop(context),
            icon: const Icon(LucideIcons.x, size: 20),
          ),
          Expanded(
            child: Text(
              '合并 · ${widget.title}',
              style: Theme.of(context).textTheme.titleMedium,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: 8),
          if (pending.isNotEmpty)
            TextButton.icon(
              onPressed: _next,
              label: Text('待处理 ${pending.length}'),
              icon: const Icon(LucideIcons.arrowDown, size: 16),
              iconAlignment: IconAlignment.end,
            )
          else
            FilledButton(onPressed: _confirm, child: const Text('确认合并')),
        ],
      ),
    );
  }

  Widget _navigation(List<NoteMergeConflict> pending) {
    final preview = _version == _Version.merged;
    final current = preview ? _previewIndex : _numbers[_pageId]! - 1;
    final length = preview ? _result!.pages.length : _pageIds.length;
    void turn(int step) {
      setState(() {
        if (!preview) {
          _openPage(_pageIds[current + step]);
          return;
        }
        _previewIndex += step;
        // A duplicated page follows its original and shares the same decision.
        final page = _result!.pages[_previewIndex];
        _pageId = _numbers.containsKey(page.id)
            ? page.id
            : _result!.pages[_previewIndex - 1].id;
        _selected = _issues.isEmpty ? _other.firstOrNull : null;
      });
      if (_items.hasClients) _items.jumpTo(0);
    }

    Widget view(_Version side, String label, bool enabled) => ChoiceChip(
      showCheckmark: false,
      label: Text(label),
      selected: _version == side,
      onSelected: !enabled
          ? null
          : (_) => setState(() {
              if (side == _Version.merged) {
                _preview();
              } else {
                _version = side;
                _error = null;
              }
            }),
    );
    final number = preview ? current + 1 : _numbers[_page?.id] ?? current + 1;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      child: SizedBox(
        width: double.infinity,
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 4,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (length > 1)
                  IconButton(
                    tooltip: '上一页',
                    onPressed: current > 0 ? () => turn(-1) : null,
                    icon: const Icon(LucideIcons.chevronLeft, size: 20),
                  ),
                Text('第 $number 页'),
                if (length > 1)
                  IconButton(
                    tooltip: '下一页',
                    onPressed: current + 1 < length ? () => turn(1) : null,
                    icon: const Icon(LucideIcons.chevronRight, size: 20),
                  ),
              ],
            ),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                view(
                  _Version.local,
                  '本机',
                  _plan.localPages.containsKey(_pageId),
                ),
                view(
                  _Version.remote,
                  '对方',
                  _plan.remotePages.containsKey(_pageId),
                ),
                if (pending.isEmpty) view(_Version.merged, '合并后', true),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _sheet() {
    final page = _page;
    if (page == null) return const Center(child: Text('未保留此页'));
    return NoteMergePaper(
      page: page,
      media: widget.media,
      regions: _version == _Version.merged ? const {} : _regions(page),
      selectedKey: _selected?.key,
      resolvedKeys: {
        for (final item in _issues)
          if (_resolved(item)) item.key,
      },
      focusRevision: _focus,
      onSelect: (key) =>
          _pick(_issues.where((item) => item.key == key).firstOrNull),
    );
  }

  double _rowExtent(BuildContext context, bool horizontal) {
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    return horizontal ? 136 * scale.clamp(1, 1.8) : 32 + 32 * scale;
  }

  Widget _inspector(bool wide) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final selected = _selected;
    final singleProperty = _issues.isEmpty && _other.length == 1;
    final rows = singleProperty ? const <NoteMergeConflict>[] : _rows;
    final title = selected == null
        ? (_issues.isEmpty ? '本页没有冲突' : '整页处理')
        : singleProperty && selected.key == 'metadata/deletedAt'
        ? (_plan.localInTrash ? '本机已删除' : '对方已删除')
        : _description(selected);
    final lineHeight = _rowExtent(context, false);
    final buttons = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: theme.textTheme.titleSmall,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (selected?.pageId != null)
                TextButton.icon(
                  onPressed: () => _pick(null),
                  icon: const Icon(LucideIcons.scan, size: 16),
                  label: const Text('整页'),
                )
              else if (_issues.isNotEmpty)
                Text(
                  '${_issues.where(_resolved).length} / ${_issues.length} 处',
                  style: theme.textTheme.bodySmall,
                ),
            ],
          ),
          if (selected != null || _issues.isNotEmpty) ...[
            const SizedBox(height: 6),
            if (selected == null) _pageActions() else _itemActions(selected),
          ],
        ],
      ),
    );
    final list = ListView.builder(
      controller: _items,
      scrollDirection: wide ? Axis.vertical : Axis.horizontal,
      itemCount: rows.length,
      itemExtent: _rowExtent(context, !wide),
      padding: const EdgeInsets.all(6),
      itemBuilder: (context, index) => _row(rows[index], index, wide),
    );
    if (wide) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * .48,
            ),
            child: SingleChildScrollView(child: buttons),
          ),
          if (rows.isNotEmpty) ...[
            Divider(
              height: 1,
              color: colors.outlineVariant,
              indent: 12,
              endIndent: 12,
            ),
            Expanded(child: list),
          ],
        ],
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (rows.isNotEmpty) SizedBox(height: lineHeight + 12, child: list),
        Flexible(child: SingleChildScrollView(child: buttons)),
      ],
    );
  }

  String _description(NoteMergeConflict issue) {
    if (!issue.isObject) {
      if (issue.key.startsWith('page/')) {
        return _haveBoth ? '纸张与标记' : '整页';
      }
      return issue.label;
    }
    final object = issue.localObject ?? issue.remoteObject!;
    return switch (object.type) {
      ObjectType.ink => '笔迹',
      ObjectType.image => '图片',
      ObjectType.text => '文字',
      ObjectType.shape => '图形',
    };
  }

  String _difference(NoteMergeConflict issue) {
    final whole = _whole[issue.pageId];
    final pick = whole ?? _choices[issue.key];
    if (pick != null) {
      if (pick == NoteMergeChoice.both) return '两版都留';
      final local = pick == NoteMergeChoice.local;
      if (issue.key == 'metadata/deletedAt' ||
          issue.key == 'metadata/folderId') {
        return local ? issue.localSummary : issue.remoteSummary;
      }
      if (issue.isObject &&
          (local ? issue.localObject : issue.remoteObject) == null) {
        return '不保留';
      }
      if (issue.pageId != null &&
          (local ? issue.localPage : issue.remotePage) == null) {
        return '不保留此页';
      }
      return local ? '保留本机' : '保留对方';
    }
    if (issue.key == 'metadata/deletedAt') {
      return _plan.localInTrash ? '本机已删除' : '对方已删除';
    }
    if (issue.pageId == null) return '两版不同';
    if (issue.localPage == null ||
        (issue.isObject && issue.localObject == null)) {
      return _plan.hasBase ? '本机已删除' : '仅对方有';
    }
    if (issue.remotePage == null ||
        (issue.isObject && issue.remoteObject == null)) {
      return _plan.hasBase ? '对方已删除' : '仅本机有';
    }
    if (issue.localPage!.id != issue.remotePage!.id) return '移到了不同页';
    return _plan.hasBase ? '双方均有改动' : '两版不同';
  }

  Widget _row(NoteMergeConflict issue, int index, bool wide) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final active = issue == _selected;
    final done = _resolved(issue);
    final name = _description(issue);
    final label = issue.isObject ? '$name ${index + 1}' : name;
    final detail = _difference(issue);
    final child = Row(
      children: [
        if (wide || done) ...[
          Icon(
            done
                ? LucideIcons.check
                : switch ((issue.localObject ?? issue.remoteObject)?.type) {
                    ObjectType.ink => LucideIcons.penLine,
                    ObjectType.image => LucideIcons.image,
                    ObjectType.text => LucideIcons.type,
                    ObjectType.shape => LucideIcons.shapes,
                    null => LucideIcons.file,
                  },
            size: 17,
            color: active || done ? colors.primary : colors.onSurfaceVariant,
          ),
          const SizedBox(width: 9),
        ],
        Expanded(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              Text(
                detail,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ],
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
      child: Material(
        color: active
            ? colors.primary.withValues(alpha: .14)
            : Colors.transparent,
        shape: noteSurfaceShape,
        child: InkWell(
          key: ValueKey('merge-issue-${issue.key}'),
          customBorder: noteSurfaceShape,
          onTap: () => _pick(issue),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: child,
          ),
        ),
      ),
    );
  }

  Widget _action(
    String name,
    bool selected,
    VoidCallback tap, {
    bool remove = false,
  }) {
    return ChoiceChip(
      showCheckmark: false,
      label: Text(name),
      selected: selected,
      labelStyle: remove
          ? TextStyle(color: Theme.of(context).colorScheme.error)
          : null,
      onSelected: (_) => tap(),
    );
  }

  Widget _pageActions() {
    final whole = _whole[_pageId];
    final existsHere = _plan.localPages.containsKey(_pageId);
    final existsThere = _plan.remotePages.containsKey(_pageId);
    final canCombine =
        _haveBoth && _issues.any((issue) => issue.oneSidedObject);
    final onlySeparate = _issues.every((issue) => issue.oneSidedObject);
    return Wrap(
      spacing: 8,
      runSpacing: 6,
      children: [
        if (canCombine)
          _action(
            onlySeparate ? '合到一页' : '保留单侧内容',
            whole == null &&
                _issues
                    .where((issue) => issue.oneSidedObject)
                    .every(
                      (issue) =>
                          _choices[issue.key] ==
                          (issue.localObject != null
                              ? NoteMergeChoice.local
                              : NoteMergeChoice.remote),
                    ),
            _combine,
          ),
        _action(
          existsHere ? '本机整页' : '不留此页',
          whole == NoteMergeChoice.local,
          () => _choosePage(NoteMergeChoice.local),
          remove: !existsHere,
        ),
        _action(
          existsThere ? '对方整页' : '不留此页',
          whole == NoteMergeChoice.remote,
          () => _choosePage(NoteMergeChoice.remote),
          remove: !existsThere,
        ),
        if (_haveBoth)
          _action(
            '两版都留',
            whole == NoteMergeChoice.both,
            () => _choosePage(NoteMergeChoice.both),
          ),
      ],
    );
  }

  Widget _itemActions(NoteMergeConflict issue) {
    final choice = _whole[issue.pageId] ?? _choices[issue.key];
    if (issue.key == 'metadata/deletedAt') {
      final trashedHere = _plan.localInTrash;
      final keep = trashedHere ? NoteMergeChoice.remote : NoteMergeChoice.local;
      final trash = trashedHere
          ? NoteMergeChoice.local
          : NoteMergeChoice.remote;
      return Wrap(
        spacing: 8,
        runSpacing: 6,
        children: [
          _action('保留笔记', choice == keep, () => _chooseItem(issue, keep)),
          _action(
            '移入回收站',
            choice == trash,
            () => _chooseItem(issue, trash),
            remove: true,
          ),
        ],
      );
    }
    final presentHere = !issue.oneSidedObject || issue.localObject != null;
    final presentThere = !issue.oneSidedObject || issue.remoteObject != null;
    final page = issue.key.startsWith('page/') && !_haveBoth;
    if (page) return _pageActions();
    final showText =
        !issue.isObject ||
        (issue.localObject ?? issue.remoteObject)?.type == ObjectType.text;
    final info = _difference(issue);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (issue.key == 'metadata/folderId') ...[
          // Shared prefixes can span several lines; the last folder is often
          // the only difference. Let the inspector scroll the full paths.
          Text('本机：${issue.localSummary}'),
          Text('对方：${issue.remoteSummary}'),
        ] else if (showText) ...[
          Text(
            '本机：${issue.localSummary}',
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
          Text(
            '对方：${issue.remoteSummary}',
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
        ] else if (choice == null)
          Text(info, style: Theme.of(context).textTheme.bodyMedium),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            _action(
              presentHere ? '保留本机' : '不保留',
              choice == NoteMergeChoice.local,
              () => _chooseItem(issue, NoteMergeChoice.local),
              remove: !presentHere,
            ),
            _action(
              presentThere ? '保留对方' : '不保留',
              choice == NoteMergeChoice.remote,
              () => _chooseItem(issue, NoteMergeChoice.remote),
              remove: !presentThere,
            ),
            if (issue.allowBoth)
              _action(
                '两版都留',
                choice == NoteMergeChoice.both,
                () => _chooseItem(issue, NoteMergeChoice.both),
              ),
          ],
        ),
      ],
    );
  }
}
