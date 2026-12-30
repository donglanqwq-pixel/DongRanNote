import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../core/continuous_layout.dart';
import '../core/ink.dart';
import '../core/models.dart';
import '../data/library_repository.dart';
import '../data/media_service.dart';
import 'common.dart';
import 'continuous_paper_clip.dart';
import 'menu_motion.dart';
import 'note_dialog.dart';
import 'note_dialog_route.dart';
import 'note_menu.dart';
import 'card_menu.dart';
import 'note_painter.dart';
import 'note_windows.dart';

part 'snapshot_continuous_preview.dart';

Future<void> showAutomaticNoteSnapshots(
  BuildContext context,
  LibraryRepository repository,
  String noteId,
) async {
  if (!context.mounted || !repository.supportsAutomaticSnapshots) return;
  final origin = ModalRoute.of(context);
  if (origin != null && !origin.isCurrent) return;
  final snapshots = await guarded(
    context,
    () => repository.noteSnapshots(noteId),
  );
  if (!context.mounted ||
      snapshots == null ||
      (origin != null && !origin.isCurrent)) {
    return;
  }
  await showNoteDialog<void>(
    context: context,
    builder: (_) => _SnapshotWorkspace(
      repository: repository,
      noteId: noteId,
      snapshots: snapshots,
    ),
  );
}

class _ReadyPage {
  _ReadyPage(this.version, this.page, this.media);
  final String version;
  final NotePage page;
  final MediaService media;
  final ink = InkRenderCache();
  int _views = 0;
  bool _released = false;

  void attach() => _views++;
  void detach() {
    _views--;
    if (_released && _views == 0) _dispose();
  }

  /// The workspace and both sides of a layout cross-fade may share one image.
  /// Release decoded pixels only after the last painted view has left.
  void release() {
    if (_released) return;
    _released = true;
    if (_views == 0) _dispose();
  }

  void _dispose() {
    ink.dispose();
    media.dispose();
  }
}

class _SnapshotWorkspace extends StatefulWidget {
  const _SnapshotWorkspace({
    required this.repository,
    required this.noteId,
    required this.snapshots,
  });
  final LibraryRepository repository;
  final String noteId;
  final List<NoteSnapshotInfo> snapshots;
  @override
  State<_SnapshotWorkspace> createState() => _SnapshotWorkspaceState();
}

class _SnapshotWorkspaceState extends State<_SnapshotWorkspace> {
  late List<NoteSnapshotInfo> _versions = widget.snapshots;
  NoteSnapshotInfo? _selected;
  NoteSnapshotPreview? _preview;
  NoteSnapshotPreview? _display;
  String? _shownPage;
  Set<String> _visiblePages = {};
  int _jumpSerial = 0;
  bool _jumpPending = false;
  final _cache = <String, _ReadyPage>{};
  int _cacheBytes = 0, _cachePixels = 0;
  final _selectedPages = <String>{};
  String? _requestedPage;
  int _generation = 0;
  bool _loading = false, _draining = false, _busy = false;
  bool _mobilePreview = false;
  bool _selectingPages = false;
  bool _wholeVersionRestored = false;
  String? _error;
  bool _titleVisible = true;
  Timer? _titleNoticeTimer;
  BuildContext? _actionsContext, _previewHeaderContext, _titleActionsContext;
  NoteSnapshotRestoreResult? _undo;
  bool _started = false;
  final _versionScroll = ScrollController();

  Duration get _duration => const Duration(milliseconds: 220);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_started) {
      _started = true;
      if (MediaQuery.sizeOf(context).width >= 760 && _versions.isNotEmpty) {
        _select(_versions.first, rebuild: false);
      }
    }
  }

  void _select(NoteSnapshotInfo version, {bool rebuild = true}) {
    void update() {
      if (_selected?.id != version.id) {
        _selectedPages.clear();
        _selectingPages = false;
        _wholeVersionRestored = false;
        _preview = null;
        _requestedPage = null;
        _visiblePages = {};
        _jumpPending = false;
      }
      _selected = version;
      _mobilePreview = true;
      _loading = true;
      _error = null;
      _generation++;
    }

    if (rebuild) {
      setState(update);
    } else {
      update();
    }
    unawaited(_drain());
  }

  void _requestPage(String id) {
    if (_busy) return;
    setState(() {
      _requestedPage = id;
      _jumpPending = true;
      _generation++;
      _loading = true;
      _error = null;
    });
    unawaited(_drain());
  }

  int _pageBytes(NotePage page) => page.objects.fold<int>(
    256,
    (total, object) => total + 256 + object.points.length * 48,
  );

  void _viewportChanged(String version, String active, Set<String> visible) {
    if (!mounted ||
        _busy ||
        _jumpPending ||
        _selected?.id != version ||
        _display?.info.id != version) {
      return;
    }
    setState(() {
      _requestedPage = _shownPage = active;
      _visiblePages = {...visible, active};
      _trimCache();
    });
    unawaited(_drain());
  }

  // A page straddling the viewport boundary remains live until it scrolls
  // away. Only off-screen pages can be reclaimed to meet the LRU budgets.
  void _trimCache() {
    while (_cacheBytes > 8 * 1024 * 1024 ||
        _cachePixels > 16 * 1024 * 1024 ||
        _cache.length > 4) {
      final key = _cache.keys.where((key) {
        final entry = _cache[key]!;
        return entry.version != _selected?.id ||
            (!_visiblePages.contains(entry.page.id) &&
                entry.page.id != _requestedPage);
      }).firstOrNull;
      if (key == null) break;
      final old = _cache.remove(key)!;
      _cacheBytes -= _pageBytes(old.page);
      _cachePixels -= old.media.cachedPixelBytes;
      old.release();
    }
  }

  Future<_ReadyPage?> _prepare(
    String version,
    String id,
    bool Function() current,
  ) async {
    final key = '$version/$id';
    final cached = _cache.remove(key);
    if (cached != null) return _cache[key] = cached;
    final page = await widget.repository.noteSnapshotPage(
      widget.noteId,
      version,
      id,
      shouldContinue: current,
    );
    if (!current()) return null;
    final media = MediaService(
      widget.repository,
      pixelBudget: 16 * 1024 * 1024,
      reuseSourcePdf: false,
      readOriginal: (asset) =>
          widget.repository.noteSnapshotAsset(widget.noteId, version, asset),
    );
    try {
      await media.preparePage(page, pixels: 1200);
      if (!current()) return null;
      final ready = _ReadyPage(version, page, media);
      _cache[key] = ready;
      _cacheBytes += _pageBytes(page);
      _cachePixels += media.cachedPixelBytes;
      return ready;
    } finally {
      if (!_cache.containsKey(key)) media.dispose();
    }
  }

  Future<void> _drain() async {
    if (_draining || !mounted || _selected == null || _busy) return;
    _draining = true;
    try {
      while (mounted && !_busy && _selected != null) {
        final generation = _generation;
        final version = _selected!.id;
        bool current() => mounted && generation == _generation && !_busy;
        try {
          if (_loading) {
            final preview =
                _preview ??
                await widget.repository.noteSnapshotPreview(
                  widget.noteId,
                  version,
                );
            if (!current()) continue;
            final id = _requestedPage ?? preview.pageIds.firstOrNull;
            setState(() {
              _preview = preview;
              _requestedPage = id;
            });
            if (id != null) {
              await _prepare(version, id, current);
              if (!current()) continue;
            }
            setState(() {
              _display = id == null ? null : preview;
              _shownPage = id;
              _visiblePages = {?id};
              if (_jumpPending) _jumpSerial++;
              _jumpPending = _loading = false;
              _trimCache();
            });
          }
          // Read only the sheets intersecting the current viewport. A rapid
          // drag can skip a page before decoding or rendering it.
          final missing = [_requestedPage, ..._visiblePages]
              .whereType<String>()
              .where((id) => !_cache.containsKey('$version/$id'))
              .firstOrNull;
          if (missing == null) break;
          bool visible() =>
              current() && _mobilePreview && _visiblePages.contains(missing);
          if (!visible()) break;
          try {
            await _prepare(version, missing, visible);
          } catch (_) {
            if (visible()) rethrow;
          }
          if (current()) setState(_trimCache);
        } catch (error) {
          if (!current()) continue;
          setState(() {
            _jumpPending = _loading = false;
            _error = '$error';
          });
          break;
        }
      }
    } finally {
      _draining = false;
    }
  }

  Future<void> _operate(String action, {NoteSnapshotInfo? target}) async {
    final version = target ?? _selected;
    if (_busy ||
        version == null ||
        (action == 'pages' && (_loading || _error != null))) {
      return;
    }
    setState(() {
      _busy = true;
      _generation++;
      _error = null;
    });
    try {
      if (action == 'copy') {
        final copy = await widget.repository.copyNoteSnapshot(
          widget.noteId,
          version.id,
        );
        if (mounted) _notify('已另存为 ${copy.title}');
      } else {
        final result = await NoteWindows.withOtherEditors(
          context,
          widget.repository,
          () => action == 'pages'
              ? widget.repository.recoverNoteSnapshotPages(
                  widget.noteId,
                  version.id,
                  Set.of(_selectedPages),
                )
              : widget.repository.restoreNoteSnapshot(
                  widget.noteId,
                  version.id,
                ),
          notes: [widget.noteId],
        );
        if (!mounted) return;
        setState(() {
          _undo = result;
          _wholeVersionRestored = action == 'restore';
          if (_wholeVersionRestored) _selectingPages = false;
          _selectedPages.clear();
        });
        _notify(action == 'pages' ? '已取回所选页面' : '已恢复到此版本');
        await _refreshVersions();
      }
    } catch (error) {
      if (mounted) setState(() => _error = '操作未完成：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
      if (mounted) unawaited(_drain());
    }
  }

  Future<void> _refreshVersions() async {
    try {
      final versions = await widget.repository.noteSnapshots(widget.noteId);
      if (!mounted) return;
      final previous = _selected;
      if (previous != null &&
          versions.any((version) => version.id == previous.id)) {
        final preview = await widget.repository.noteSnapshotPreview(
          widget.noteId,
          previous.id,
        );
        if (mounted) {
          setState(() {
            _versions = versions;
            _preview = preview;
          });
        }
      } else {
        setState(() {
          _versions = versions;
          _preview = null;
          _requestedPage = null;
          _visiblePages = {};
          _selected = versions.firstOrNull;
          _loading = _selected != null;
          _generation++;
        });
      }
    } catch (_) {
      // Refreshing the read-only list is separate from the committed restore.
      if (mounted) _notify('笔记已保存，重新打开可刷新快照');
    }
  }

  Future<void> _undoRestore() async {
    final restore = _undo;
    if (_busy || restore == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await NoteWindows.withOtherEditors(
        context,
        widget.repository,
        () => widget.repository.undoNoteSnapshotRestore(restore),
        notes: [widget.noteId],
      );
      if (mounted) {
        setState(() {
          _undo = null;
          _wholeVersionRestored = false;
        });
        _notify('已撤回本次恢复');
        await _refreshVersions();
      }
    } catch (error) {
      if (mounted) setState(() => _error = '操作未完成：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
      if (mounted) unawaited(_drain());
    }
  }

  void _leavePreview() {
    setState(() {
      _mobilePreview = false;
      _generation++;
      _jumpPending = _loading = false;
    });
  }

  Widget _transition(Widget child) =>
      NoteContentTransition(duration: _duration, child: child);

  Widget _versionsList() {
    final foreground = NoteGlassSurface.foregroundOf(context);
    final secondary = NoteGlassSurface.secondaryForegroundOf(context);
    return KeyedSubtree(
      key: const ValueKey('snapshot-version-list'),
      child: ListView.builder(
        key: const PageStorageKey('snapshot-version-list'),
        controller: _versionScroll,
        padding: EdgeInsets.zero,
        itemCount: _versions.length + 1,
        itemBuilder: (context, index) {
          if (index == 0) {
            return Padding(
              padding: const EdgeInsets.fromLTRB(10, 4, 10, 14),
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: foreground.withValues(alpha: .05),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: foreground.withValues(alpha: .08)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '当前版本',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: secondary,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      widget.repository.catalogEntries
                              .where((n) => n.id == widget.noteId)
                              .firstOrNull
                              ?.title ??
                          '',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        color: foreground,
                      ),
                    ),
                  ],
                ),
              ),
            );
          }
          final version = _versions[index - 1];
          final group = _group(version.createdAt);
          final heading =
              index == 1 || _group(_versions[index - 2].createdAt) != group;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (heading)
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 10, 10, 8),
                  child: Text(
                    group,
                    style: TextStyle(
                      color: secondary,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              _versionRow(version),
            ],
          );
        },
      ),
    );
  }

  Widget _versionRow(NoteSnapshotInfo version) {
    final selected = _selected?.id == version.id;
    final foreground = NoteGlassSurface.foregroundOf(context);
    final secondary = NoteGlassSurface.secondaryForegroundOf(context);
    final accent = NoteGlassSurface.accentOf(context);
    final primary = TextStyle(
      color: foreground,
      fontSize: 15,
      height: 1.25,
      fontWeight: FontWeight.w500,
    );
    final secondaryStyle = TextStyle(
      color: secondary,
      fontSize: 13,
      height: 1.25,
    );
    final scaler = MediaQuery.textScalerOf(context);
    final line = math.max(24.0, scaler.scale(15) * 1.25);
    final count = '${version.pageCount} 页';
    final measure = TextPainter(
      text: TextSpan(text: count, style: secondaryStyle),
      textDirection: Directionality.of(context),
      textScaler: scaler,
    )..layout();
    final firstColumn = math.max(32.0, measure.width);
    measure.dispose();
    final rowBg = selected ? accent.withValues(alpha: .14) : Colors.transparent;
    return NoteCardMenuAnchor(
      child: Semantics(
        key: ValueKey('note-snapshot-${version.id}'),
        selected: selected,
        child: AnimatedContainer(
          duration: _duration,
          decoration: BoxDecoration(
            color: rowBg,
            borderRadius: BorderRadius.circular(10),
          ),
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              border: selected
                  ? Border.all(color: accent.withValues(alpha: .35))
                  : null,
            ),
            child: Material(
              color: Colors.transparent,
              borderRadius: BorderRadius.circular(10),
              clipBehavior: Clip.antiAlias,
              child: NoteCardMenuContent(
                background: rowBg,
                child: InkWell(
                  onTap: _busy ? null : () => _select(version),
                  child: Stack(
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 12,
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SizedBox(
                              width: firstColumn,
                              child: Column(
                                children: [
                                  SizedBox(
                                    height: line,
                                    child: Center(
                                      child: Icon(
                                        LucideIcons.history,
                                        key: const ValueKey(
                                          'snapshot-history-icon',
                                        ),
                                        size: 17,
                                        color: selected ? accent : secondary,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  SizedBox(
                                    height: line,
                                    child: Center(
                                      child: Text(
                                        count,
                                        key: ValueKey(
                                          'snapshot-count-${version.id}',
                                        ),
                                        style: secondaryStyle,
                                        maxLines: 1,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: SingleChildScrollView(
                                scrollDirection: Axis.horizontal,
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    SizedBox(
                                      height: line,
                                      child: Align(
                                        alignment: Alignment.centerLeft,
                                        child: Text(
                                          dateLabel(
                                            version.createdAt.toLocal(),
                                          ),
                                          key: ValueKey(
                                            'snapshot-date-${version.id}',
                                          ),
                                          style: primary,
                                          maxLines: 1,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    SizedBox(
                                      height: line,
                                      child: Align(
                                        alignment: Alignment.centerLeft,
                                        child: Text(
                                          _time(version.createdAt),
                                          key: ValueKey(
                                            'snapshot-time-${version.id}',
                                          ),
                                          style: primary,
                                          maxLines: 1,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(width: 44),
                          ],
                        ),
                      ),
                      Positioned(
                        right: 4,
                        top: 12 + (line - 44) / 2,
                        child: SizedBox.square(
                          dimension: 44,
                          child: _snapshotMenu(version),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _snapshotMenu(NoteSnapshotInfo version) => NoteMenuButton<String>(
    key: ValueKey('snapshot-menu-${version.id}'),
    tooltip: '快照操作',
    icon: const Icon(LucideIcons.ellipsis, size: 18),
    alignToEnd: true,
    itemBuilder: (menuContext) => [
      PopupMenuItem(
        value: 'copy',
        enabled: !_busy,
        child: noteMenuRow(menuContext, LucideIcons.copyPlus, '另存笔记'),
      ),
      PopupMenuItem(
        value: 'restore',
        enabled: !_busy,
        child: noteMenuRow(menuContext, LucideIcons.rotateCcw, '恢复至此'),
      ),
    ],
    onSelected: (action) {
      if (_busy) return;
      if (_selected?.id != version.id) _select(version);
      unawaited(_operate(action, target: version));
    },
  );

  Widget _pagePicker(NoteSnapshotPreview? preview) => _SnapshotPagePicker(
    key: ValueKey('snapshot-pages-${_selected?.id}'),
    preview: preview,
    requestedPage: _requestedPage,
    selecting: _selectingPages,
    selectedPages: Set.of(_selectedPages),
    busy: _busy,
    duration: _duration,
    onPage: (id) {
      if (_selectingPages) {
        setState(() {
          if (!_selectedPages.add(id)) _selectedPages.remove(id);
        });
      }
      _requestPage(id);
    },
  );

  Widget _actions() {
    final canApply =
        !_busy &&
        !_loading &&
        _selected != null &&
        _display != null &&
        _error == null;
    final secondary = NoteGlassSurface.secondaryForegroundOf(context);
    return Wrap(
      alignment: WrapAlignment.end,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 8,
      runSpacing: 4,
      children: [
        Text(
          '已选 ${_selectedPages.length} 页',
          style: TextStyle(color: secondary),
        ),
        TextButton(
          onPressed: _busy || _preview == null
              ? null
              : () => setState(() => _selectedPages.addAll(_preview!.pageIds)),
          child: const Text('全选'),
        ),
        FilledButton.icon(
          key: const ValueKey('snapshot-recover-pages'),
          onPressed: canApply && _selectedPages.isNotEmpty
              ? () => _operate('pages')
              : null,
          icon: const Icon(LucideIcons.files, size: 18),
          label: const Text('取回所选'),
        ),
      ],
    );
  }

  Widget _previewPane() => LayoutBuilder(
    builder: (_, constraints) {
      final preview = _preview;
      final display = _display;
      final finished =
          _wholeVersionRestored ||
          (_undo != null && _selectingPages && _selectedPages.isEmpty);
      final foreground = NoteGlassSurface.foregroundOf(context);
      final secondary = NoteGlassSurface.secondaryForegroundOf(context);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: constraints.maxHeight * .28),
            child: Builder(
              builder: (context) {
                _previewHeaderContext = context;
                return SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      NotePresence(
                        visible: _selected != null,
                        axis: Axis.vertical,
                        child: Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  _selected == null
                                      ? ''
                                      : _dateTime(_selected!.createdAt),
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: secondary,
                                  ),
                                ),
                              ),
                              NotePresence(
                                visible: MediaQuery.sizeOf(context).width < 760,
                                axis: Axis.horizontal,
                                child: _selected == null
                                    ? const SizedBox.shrink()
                                    : _snapshotMenu(_selected!),
                              ),
                            ],
                          ),
                        ),
                      ),
                      _transition(
                        Row(
                          key: ValueKey(
                            'snapshot-controls-${preview?.info.id ?? 'loading'}',
                          ),
                          children: [
                            Expanded(child: _pagePicker(preview)),
                            NotePresence(
                              visible: _undo != null,
                              axis: Axis.horizontal,
                              child: _undoButton(),
                            ),
                            TextButton(
                              key: const ValueKey('snapshot-select-pages'),
                              onPressed:
                                  _busy ||
                                      (!finished &&
                                          (preview == null ||
                                              preview.pageIds.isEmpty))
                                  ? null
                                  : () {
                                      if (finished) {
                                        Navigator.pop(context);
                                        return;
                                      }
                                      setState(() {
                                        _selectingPages = !_selectingPages;
                                        _selectedPages.clear();
                                      });
                                    },
                              child: Text(
                                _selectingPages || finished ? '完成' : '选择页面',
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 10),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: DecoratedBox(
                key: const ValueKey('snapshot-preview-frame'),
                decoration: BoxDecoration(
                  color: foreground.withValues(alpha: .06),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: foreground.withValues(alpha: .08)),
                ),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _transition(
                      display == null
                          ? Center(
                              key: const ValueKey('snapshot-empty-preview'),
                              child: Icon(
                                LucideIcons.fileClock,
                                size: 32,
                                color: secondary,
                              ),
                            )
                          : _SnapshotContinuousPreview(
                              key: ValueKey(display.info.id),
                              pageIds: display.pageIds,
                              activePage: _shownPage!,
                              jumpSerial: _jumpSerial,
                              pages: {
                                for (final page in _cache.values)
                                  if (page.version == display.info.id)
                                    page.page.id: page,
                              },
                              onViewport: (active, visible) => _viewportChanged(
                                display.info.id,
                                active,
                                visible,
                              ),
                            ),
                    ),
                    IgnorePointer(
                      child: NotePresence(
                        visible: _loading || _busy,
                        child: const Center(
                          child: SizedBox.square(
                            dimension: 28,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          TweenAnimationBuilder<double>(
            tween: Tween(end: _selectingPages ? 1 : 0),
            duration: _duration,
            curve: Curves.easeInOutCubic,
            builder: (_, value, child) => ClipRect(
              child: Align(
                heightFactor: value,
                child: IgnorePointer(
                  ignoring: value < 1 || !_selectingPages,
                  child: ExcludeFocus(
                    excluding: value < 1 || !_selectingPages,
                    child: ExcludeSemantics(
                      excluding: value < 1 || !_selectingPages,
                      child: Opacity(opacity: value, child: child),
                    ),
                  ),
                ),
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.only(top: 10),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: constraints.maxHeight * .32,
                ),
                child: SingleChildScrollView(
                  key: const ValueKey('snapshot-actions-scroll'),
                  child: Builder(
                    builder: (context) {
                      _actionsContext = context;
                      return _actions();
                    },
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    },
  );
  void _notify(String message) {
    // New persistent actions must have completed layout before measuring them.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      Rect? avoid;
      for (final target in [if (_selectingPages) _actionsContext]) {
        if (target?.mounted != true) continue;
        final box = target!.findRenderObject() as RenderBox?;
        if (box == null || !box.hasSize) continue;
        final rect = box.localToGlobal(Offset.zero) & box.size;
        avoid = avoid == null ? rect : avoid.expandToInclude(rect);
      }
      Rect? bounds(BuildContext? target) {
        if (target?.mounted != true) return null;
        final box = target!.findRenderObject() as RenderBox?;
        return box == null || !box.hasSize
            ? null
            : box.localToGlobal(Offset.zero) & box.size;
      }

      final header = bounds(_previewHeaderContext);
      final titleActions = bounds(_titleActionsContext);
      final text = TextPainter(
        text: TextSpan(
          text: message,
          style: Theme.of(context).textTheme.bodyMedium,
        ),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout();
      final minimumHeight = text.height + 24;
      text.dispose();
      Rect? region;
      if (avoid != null &&
          header != null &&
          titleActions != null &&
          avoid.top - header.bottom < minimumHeight + 32) {
        // On a short screen there is no readable strip between page controls
        // and persistent actions. Use the non-interactive title area instead,
        // leaving both back/close buttons and all page commands visible.
        final safe = MediaQuery.paddingOf(context);
        region = Rect.fromLTRB(
          math.max(16, safe.left),
          math.max(16, safe.top),
          titleActions.left - 8,
          header.top,
        );
      }
      showNotice(context, message, avoid: avoid, region: region);
      _titleNoticeTimer?.cancel();
      setState(() => _titleVisible = region == null);
      if (region != null) {
        _titleNoticeTimer = Timer(
          const Duration(seconds: 4) +
              (noteMenuAnimationStyle(context).reverseDuration ??
                  Duration.zero),
          () {
            if (mounted) setState(() => _titleVisible = true);
          },
        );
      }
    });
  }

  Widget _undoButton() => IconButton(
    key: const ValueKey('snapshot-undo'),
    tooltip: '撤回本次恢复',
    onPressed: _busy ? null : _undoRestore,
    constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
    icon: const Icon(LucideIcons.undo2, size: 20),
  );

  Widget _feedback() {
    final error = _error;
    return _transition(
      error == null
          ? const SizedBox.shrink()
          : Padding(
              key: ValueKey(error),
              padding: const EdgeInsets.only(top: 10),
              child: Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                children: [
                  Text(
                    error,
                    style: TextStyle(color: noteDestructiveColorFor(context)),
                  ),
                  TextButton(
                    onPressed: _busy
                        ? null
                        : () {
                            setState(() {
                              _error = null;
                              _loading = true;
                              _generation++;
                            });
                            unawaited(_drain());
                          },
                    child: const Text('重新预览'),
                  ),
                ],
              ),
            ),
    );
  }

  Widget _workspaceTransition(Widget child) => LayoutBuilder(
    builder: (_, bounds) => ClipRect(
      // The outgoing two-column layout keeps its measured size while fading;
      // resizing the window must not squeeze its buttons into the narrow pane.
      child: _transition(
        OverflowBox(
          key: child.key,
          alignment: Alignment.topLeft,
          minWidth: bounds.maxWidth,
          maxWidth: bounds.maxWidth,
          minHeight: bounds.maxHeight,
          maxHeight: bounds.maxHeight,
          child: SizedBox(
            width: bounds.maxWidth,
            height: bounds.maxHeight,
            child: child,
          ),
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).width < 760;
    final showPreview = !compact || _mobilePreview;
    final media = MediaQuery.of(context);
    final availableHeight =
        media.size.height -
        media.padding.vertical -
        media.viewInsets.vertical -
        48;
    return PopScope(
      canPop: !_busy && (_undo != null || !(compact && _mobilePreview)),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_busy && compact && _mobilePreview) {
          _leavePreview();
        }
      },
      child: NoteDialog(
        width: 1020,
        scrollContent: false,
        title: '自动快照',
        titleVisible: _titleVisible,
        titleTrailing: Builder(
          builder: (context) {
            _titleActionsContext = context;
            return Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                NotePresence(
                  visible: compact && _mobilePreview,
                  axis: Axis.horizontal,
                  child: IconButton(
                    tooltip: '返回版本列表',
                    onPressed: _busy ? null : _leavePreview,
                    icon: const Icon(LucideIcons.arrowLeft, size: 20),
                  ),
                ),
                if (!showPreview && _undo != null) _undoButton(),
                IconButton(
                  tooltip: '关闭快照',
                  onPressed: _busy ? null : () => Navigator.pop(context),
                  icon: const Icon(LucideIcons.x, size: 20),
                ),
              ],
            );
          },
        ),
        content: SizedBox(
          height: math.max(120, math.min(620, availableHeight * .68)),
          child: _versions.isEmpty
              ? const Center(child: Text('暂无自动快照'))
              : Column(
                  children: [
                    Expanded(
                      child: _workspaceTransition(
                        compact
                            ? (showPreview
                                  ? KeyedSubtree(
                                      key: const ValueKey(
                                        'mobile-snapshot-preview',
                                      ),
                                      child: _previewPane(),
                                    )
                                  : KeyedSubtree(
                                      key: const ValueKey(
                                        'mobile-snapshot-versions',
                                      ),
                                      child: _versionsList(),
                                    ))
                            : Row(
                                key: const ValueKey('snapshot-split-view'),
                                children: [
                                  SizedBox(width: 230, child: _versionsList()),
                                  const VerticalDivider(width: 25),
                                  Expanded(child: _previewPane()),
                                ],
                              ),
                      ),
                    ),
                    _feedback(),
                  ],
                ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    _generation++;
    _titleNoticeTimer?.cancel();
    for (final ready in _cache.values) {
      ready.release();
    }
    _cache.clear();
    _display = null;
    _versionScroll.dispose();
    super.dispose();
  }
}

class _SnapshotPagePicker extends StatefulWidget {
  const _SnapshotPagePicker({
    super.key,
    required this.preview,
    required this.requestedPage,
    required this.selecting,
    required this.selectedPages,
    required this.busy,
    required this.duration,
    required this.onPage,
  });
  final NoteSnapshotPreview? preview;
  final String? requestedPage;
  final bool selecting, busy;
  final Set<String> selectedPages;
  final Duration duration;
  final ValueChanged<String> onPage;
  @override
  State<_SnapshotPagePicker> createState() => _SnapshotPagePickerState();
}

class _SnapshotPagePickerState extends State<_SnapshotPagePicker> {
  final _pageScroll = ScrollController();
  (int, double, double)? _lastTab;

  void _keepTabVisible(int active, double extent, double viewportWidth) {
    final tab = (active, extent, viewportWidth);
    if (active < 0 || _lastTab == tab) return;
    _lastTab = tab;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_pageScroll.hasClients || _lastTab != tab) {
        return;
      }
      final position = _pageScroll.position;
      final start = active * extent;
      final end = start + extent;
      if (start >= position.pixels &&
          end <= position.pixels + position.viewportDimension) {
        return;
      }
      final offset = (start + (extent - position.viewportDimension) / 2).clamp(
        0.0,
        position.maxScrollExtent,
      );
      if (offset != position.pixels) {
        unawaited(
          _pageScroll.animateTo(
            offset,
            duration: widget.duration,
            curve: Curves.easeInOutCubic,
          ),
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final preview = widget.preview;
    final scaler = MediaQuery.textScalerOf(context);
    final tabHeight = math.max(48.0, scaler.scale(20) + 12);
    // Metadata arrives before the page/media, but both loading and ready
    // controls occupy the same real tab height. Never resize the paper for it.
    if (preview == null) return SizedBox(height: tabHeight);
    final active = preview.pageIds.indexOf(widget.requestedPage ?? '');
    // Grow for the digits, not for the surrounding padding and checkbox.
    final numberWidth = TextPainter.computeWidth(
      text: TextSpan(
        text: '${preview.pageIds.length}',
        style: Theme.of(context).textTheme.labelLarge,
      ),
      textScaler: scaler,
      textDirection: Directionality.of(context),
    );
    final labelExtent = numberWidth.ceilToDouble() + 18;
    return LayoutBuilder(
      builder: (_, constraints) => TweenAnimationBuilder<double>(
        tween: Tween(end: widget.selecting ? 1 : 0),
        duration: widget.duration,
        curve: Curves.easeInOutCubic,
        builder: (_, selection, _) {
          final extent = math.max(48.0, labelExtent + 28 * selection);
          if (selection == (widget.selecting ? 1 : 0)) {
            _keepTabVisible(active, extent, constraints.maxWidth);
          }
          return SizedBox(
            height: tabHeight,
            child: TweenAnimationBuilder<double>(
              tween: Tween(end: math.max(0, active).toDouble()),
              duration: widget.duration,
              curve: Curves.easeInOutCubic,
              builder: (_, index, child) => AnimatedBuilder(
                animation: _pageScroll,
                builder: (_, _) => ClipRect(
                  child: CustomPaint(
                    painter: _PageTabIndicator(
                      index: index,
                      extent: extent,
                      scroll: _pageScroll.hasClients ? _pageScroll.offset : 0,
                      visible: active >= 0,
                    ),
                    child: child,
                  ),
                ),
              ),
              child: ListView.builder(
                key: const ValueKey('snapshot-page-list'),
                controller: _pageScroll,
                scrollDirection: Axis.horizontal,
                itemExtent: extent,
                itemCount: preview.pageIds.length,
                itemBuilder: (_, index) {
                  final id = preview.pageIds[index];
                  final difference = preview.addedPageIds.contains(id)
                      ? '当前已删除'
                      : preview.changedPageIds.contains(id)
                      ? '有修改'
                      : null;
                  return Semantics(
                    selected: id == widget.requestedPage,
                    checked: widget.selecting
                        ? widget.selectedPages.contains(id)
                        : null,
                    label:
                        '第 ${index + 1} 页${difference == null ? '' : '，$difference'}',
                    child: TextButton(
                      key: ValueKey('snapshot-page-$id'),
                      style: TextButton.styleFrom(
                        padding: EdgeInsets.zero,
                        foregroundColor: preview.changedPageIds.contains(id)
                            ? noteDestructiveColorFor(context)
                            : NoteGlassSurface.foregroundOf(context),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(6),
                        ),
                      ),
                      onPressed:
                          widget.busy || selection != (widget.selecting ? 1 : 0)
                          ? null
                          : () {
                              widget.onPage(id);
                            },
                      child: ExcludeSemantics(
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            if (selection > 0)
                              ClipRect(
                                child: Align(
                                  widthFactor: selection,
                                  child: Opacity(
                                    opacity: selection,
                                    child: IgnorePointer(
                                      child: SizedBox(
                                        width: 28,
                                        child: Checkbox(
                                          key: ValueKey(
                                            'snapshot-page-select-$id',
                                          ),
                                          value: widget.selectedPages.contains(
                                            id,
                                          ),
                                          activeColor:
                                              NoteGlassSurface.accentOf(
                                                context,
                                              ),
                                          checkColor: Colors.white,
                                          side: BorderSide(
                                            color:
                                                NoteGlassSurface.secondaryForegroundOf(
                                                  context,
                                                ),
                                            width: 1.5,
                                          ),
                                          materialTapTargetSize:
                                              MaterialTapTargetSize.shrinkWrap,
                                          onChanged: (_) {},
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            Text('${index + 1}'),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          );
        },
      ),
    );
  }

  @override
  void dispose() {
    _pageScroll.dispose();
    super.dispose();
  }
}

class _PageTabIndicator extends CustomPainter {
  const _PageTabIndicator({
    required this.index,
    required this.extent,
    required this.scroll,
    required this.visible,
  });
  final double index, extent, scroll;
  final bool visible;
  @override
  void paint(Canvas canvas, Size size) {
    if (!visible) return;
    final rect = RRect.fromRectAndRadius(
      Rect.fromLTWH(
        index * extent - scroll + 3,
        4,
        extent - 6,
        size.height - 8,
      ),
      const Radius.circular(6),
    );
    canvas.drawRRect(rect, Paint()..color = const Color(0x263b82f6));
    canvas.drawRRect(
      rect,
      Paint()
        ..color = const Color(0x883b82f6)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
  }

  @override
  bool shouldRepaint(_PageTabIndicator oldDelegate) =>
      index != oldDelegate.index ||
      extent != oldDelegate.extent ||
      scroll != oldDelegate.scroll ||
      visible != oldDelegate.visible;
}

String _group(DateTime date) {
  final now = DateTime.now();
  final local = date.toLocal();
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(local.year, local.month, local.day);
  if (day == today) return '今天';
  if (day == DateTime(now.year, now.month, now.day - 1)) return '昨天';
  return '更早';
}

String _time(DateTime date) {
  final local = date.toLocal();
  String two(int value) => value.toString().padLeft(2, '0');
  final time = '${two(local.hour)}:${two(local.minute)}';
  return time;
}

String _dateTime(DateTime date) {
  final local = date.toLocal();
  String two(int value) => value.toString().padLeft(2, '0');
  return '${dateLabel(local)} ${two(local.hour)}:${two(local.minute)}:${two(local.second)}';
}
