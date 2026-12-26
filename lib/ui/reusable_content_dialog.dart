import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../core/models.dart';
import '../data/library_repository.dart';
import '../data/media_service.dart';
import 'card_menu.dart';
import 'builtin_template_examples.dart';
import 'common.dart';
import 'library_screen.dart' show PageThumbnail;
import 'note_dialog.dart';
import 'menu_motion.dart';
import 'note_dialog_route.dart';
import 'note_menu.dart';

Future<Notebook?> showReusableContentLibrary(
  BuildContext context, {
  required LibraryRepository repository,
  NotebookKind initialKind = NotebookKind.template,
  bool picking = false,
}) => showNoteDialog<Notebook>(
  context: context,
  builder: (_) => _ReusableContentLibrary(
    repository: repository,
    initialKind: initialKind,
    picking: picking,
  ),
);

class _ReusableContentLibrary extends StatefulWidget {
  const _ReusableContentLibrary({
    required this.repository,
    required this.initialKind,
    required this.picking,
  });
  final LibraryRepository repository;
  final NotebookKind initialKind;
  final bool picking;

  @override
  State<_ReusableContentLibrary> createState() =>
      _ReusableContentLibraryState();
}

class _ReusableContentLibraryState extends State<_ReusableContentLibrary> {
  late NotebookKind _kind = widget.initialKind == NotebookKind.material
      ? NotebookKind.material
      : NotebookKind.template;
  late MediaService _media = MediaService(widget.repository);
  late int _epoch = widget.repository.restoreEpoch;
  final _search = TextEditingController();
  late final Map<NotebookCatalogEntry, Notebook> _examples = {
    for (final notebook in createBuiltinTemplateExamples())
      NotebookCatalogEntry({
        ...notebook.toJson(),
        'pageIds': notebook.pages.map((page) => page.id).toList(),
      }, 1): notebook,
  };
  NotebookCatalogEntry? _selection;
  Notebook? _loaded;
  bool _loading = false, _busy = false;
  String? _error;
  int _request = 0;

  LibraryRepository get repo => widget.repository;
  List<NotebookCatalogEntry> get _entries => [
    ...repo.queryCatalog(kind: _kind, allFolders: true, query: _search.text),
    if (_kind == NotebookKind.template)
      ..._examples.keys.where(
        (entry) => entry.title.toLowerCase().contains(
          _search.text.trim().toLowerCase(),
        ),
      ),
  ];

  @override
  void initState() {
    super.initState();
    repo.addListener(_catalogChanged);
  }

  bool _current(NotebookCatalogEntry entry, int epoch) =>
      mounted &&
      epoch == repo.restoreEpoch &&
      _entries.any((value) => identical(value, entry));

  void _clearSelection() {
    _request++;
    _selection = null;
    _loaded = null;
    _loading = false;
    _error = null;
  }

  void _catalogChanged() {
    if (!mounted) return;
    setState(() {
      if (_epoch != repo.restoreEpoch) {
        _epoch = repo.restoreEpoch;
        _clearSelection();
        _media.dispose();
        _media = MediaService(repo);
      } else if (_selection case final selected?) {
        if (!_current(selected, _epoch)) _clearSelection();
      }
    });
  }

  Future<void> _select(NotebookCatalogEntry entry) async {
    if (_busy || !_current(entry, _epoch)) return;
    final epoch = _epoch;
    final request = ++_request;
    setState(() {
      _selection = entry;
      _loaded = null;
      _loading = true;
      _error = null;
    });
    try {
      final notebook = _examples[entry] ?? await repo.loadNotebook(entry.id);
      if (!_current(entry, epoch) ||
          request != _request ||
          _selection?.id != entry.id) {
        return;
      }
      setState(() {
        _loaded = notebook;
        _loading = false;
      });
      if (!widget.picking) await _insert();
    } catch (_) {
      if (!_current(entry, epoch) || request != _request) return;
      setState(() {
        _loading = false;
        _error = '读取失败';
      });
    }
  }

  Future<void> _command(NotebookCatalogEntry entry, String command) async {
    if (_busy || _examples.containsKey(entry) || !_current(entry, _epoch)) {
      return;
    }
    final epoch = _epoch;
    setState(() => _busy = true);
    try {
      if (command == 'rename') {
        final name = await requestText(context, '重命名', value: entry.title);
        if (name == null || !_current(entry, epoch)) return;
        // A renamed entry is a new catalog revision; never return the old copy.
        setState(_clearSelection);
        await repo.renameNotebook(entry.id, name);
      } else if (command == 'delete') {
        setState(_clearSelection);
        await repo.trashNotebooks([entry.id]);
      }
    } catch (_) {
      if (mounted && epoch == repo.restoreEpoch) {
        setState(() => _error = '操作失败，请重试');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _insert() async {
    final entry = _selection;
    final notebook = _loaded;
    if (_busy ||
        _loading ||
        notebook == null ||
        entry == null ||
        !_current(entry, _epoch) ||
        notebook.id != entry.id) {
      return;
    }
    setState(() => _busy = true);
    try {
      var result = notebook;
      if (_examples.containsKey(entry) &&
          notebook.id == builtinSnowNightTemplateId) {
        final epoch = _epoch;
        final bytes = await rootBundle.load(builtinSnowNightAsset);
        if (!_current(entry, epoch)) return;
        final asset = await repo.putAsset(
          bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
          filename: 'snow-night.jpg',
          mimeType: 'image/jpeg',
        );
        if (!_current(entry, epoch)) return;
        result = notebook.copyWith(
          pages: [
            notebook.pages.single.copyWith(
              background: PageBackground(
                kind: BackgroundKind.image,
                assetId: asset.id,
              ),
            ),
          ],
        );
      }
      if (mounted) Navigator.of(context).pop(result);
    } catch (_) {
      if (mounted) setState(() => _error = '插入失败，请重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    repo.removeListener(_catalogChanged);
    _search.dispose();
    _media.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final entries = _entries;
    // LayoutBuilder can run again while this category is exiting. Keep its
    // grid identity and asynchronous previews tied to the original snapshot.
    final kind = _kind;
    final query = _search.text;
    final epoch = _epoch;
    final mediaService = _media;
    final selectedId = _selection?.id;
    final busy = _busy;
    return NoteDialog(
      title: '模板与素材',
      width: 860,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final kind in [NotebookKind.template, NotebookKind.material])
                ChoiceChip(
                  label: Text(kind == NotebookKind.template ? '模板' : '素材'),
                  selected: _kind == kind,
                  showCheckmark: false,
                  onSelected: _busy
                      ? null
                      : (_) => setState(() {
                          _kind = kind;
                          _clearSelection();
                        }),
                ),
            ],
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _search,
            enabled: !_busy,
            style: const TextStyle(fontSize: 16),
            decoration: const InputDecoration(
              hintText: '搜索名称',
              prefixIcon: Icon(LucideIcons.search, size: 20),
            ),
            onChanged: (_) => setState(_clearSelection),
          ),
          const SizedBox(height: 16),
          ClipRect(
            child: AnimatedSize(
              alignment: Alignment.topCenter,
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeInOutCubic,
              child: NoteContentTransition(
                // Only the incoming category determines the target height.
                layoutBuilder: (current, outgoing) => Stack(
                  clipBehavior: Clip.none,
                  children: [
                    for (final previous in outgoing)
                      Align(
                        key: previous.key,
                        alignment: Alignment.topCenter,
                        heightFactor: 0,
                        child: previous,
                      ),
                    if (current != null)
                      Align(
                        key: current.key,
                        alignment: Alignment.topCenter,
                        heightFactor: 1,
                        child: current,
                      ),
                  ],
                ),
                child: Column(
                  key: ValueKey(kind),
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (entries.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 32),
                        child: Center(
                          child: Text(
                            _kind == NotebookKind.template ? '还没有模板' : '还没有素材',
                          ),
                        ),
                      )
                    else
                      LayoutBuilder(
                        builder: (context, bounds) {
                          final columns = math.max(
                            1,
                            ((bounds.maxWidth + 12) / 152).floor(),
                          );
                          final width = math.min(
                            140.0,
                            (bounds.maxWidth - 12 * (columns - 1)) / columns,
                          );
                          final media = MediaQuery.of(context);
                          final fontSize = media.textScaler.scale(16);
                          final twoLines = entries.any(
                            (entry) =>
                                entry.title.runes.length * fontSize >
                                width - _ReusableCard.inset.horizontal,
                          );
                          final nameHeight =
                              (fontSize * 1.4).ceilToDouble() *
                              (twoLines ? 2 : 1);
                          final rowHeight =
                              _ReusableCard.inset.vertical +
                              _ReusableCard.previewHeight +
                              _ReusableCard.titleGap +
                              nameHeight;
                          final rows = (entries.length / columns).ceil();
                          final contentHeight =
                              rows * rowHeight + (rows - 1) * 12;
                          final viewportHeight = math.max(
                            120.0,
                            math.min(
                              480.0,
                              (media.size.height -
                                      media.padding.vertical -
                                      media.viewInsets.vertical) *
                                  .5,
                            ),
                          );
                          const fadeHeight = 12.0;
                          final scrolls = contentHeight > viewportHeight;
                          final grid = GridView.builder(
                            padding: EdgeInsets.only(
                              bottom: scrolls ? fadeHeight : 0,
                            ),
                            key: ValueKey((kind, query, epoch)),
                            primary: false,
                            gridDelegate:
                                SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: columns,
                                  crossAxisSpacing: 12,
                                  mainAxisSpacing: 12,
                                  mainAxisExtent: rowHeight,
                                ),
                            itemCount: entries.length,
                            itemBuilder: (context, index) {
                              final entry = entries[index];
                              return Align(
                                key: ValueKey((entry, epoch)),
                                alignment: Alignment.topCenter,
                                child: SizedBox(
                                  width: width,
                                  child: _ReusableCard(
                                    key: ValueKey((entry, epoch)),
                                    entry: entry,
                                    builtinPage: _examples[entry]?.pages.single,
                                    repository: repo,
                                    media: mediaService,
                                    selected: selectedId == entry.id,
                                    enabled: !busy,
                                    onTap: () => _select(entry),
                                    onCommand: (command) =>
                                        _command(entry, command),
                                  ),
                                ),
                              );
                            },
                          );
                          return SizedBox(
                            height: math.min(viewportHeight, contentHeight),
                            child: !scrolls
                                ? grid
                                : ShaderMask(
                                    blendMode: BlendMode.dstIn,
                                    shaderCallback: (bounds) =>
                                        const LinearGradient(
                                          begin: Alignment.topCenter,
                                          end: Alignment.bottomCenter,
                                          colors: [
                                            Colors.white,
                                            Colors.transparent,
                                          ],
                                        ).createShader(
                                          Rect.fromLTWH(
                                            0,
                                            bounds.height - fadeHeight,
                                            bounds.width,
                                            fadeHeight,
                                          ),
                                        ),
                                    child: grid,
                                  ),
                          );
                        },
                      ),
                    if (_loading)
                      const Padding(
                        padding: EdgeInsets.all(12),
                        child: Center(
                          child: SizedBox.square(
                            dimension: 24,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        ),
                      ),
                    if (_error != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: Wrap(
                          spacing: 8,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(_error!),
                            if (_selection != null)
                              TextButton(
                                onPressed: _busy
                                    ? null
                                    : () => _select(_selection!),
                                child: const Text('重试读取'),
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
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
        if (widget.picking)
          FilledButton(
            onPressed: _loaded == null || _loading || _busy ? null : _insert,
            child: Text(_kind == NotebookKind.template ? '插入模板' : '插入素材'),
          ),
      ],
    );
  }
}

class _ReusableCard extends StatefulWidget {
  static const inset = EdgeInsets.all(8);
  static const previewHeight = 160.0;
  static const titleGap = 8.0;

  const _ReusableCard({
    super.key,
    required this.entry,
    this.builtinPage,
    required this.repository,
    required this.media,
    required this.selected,
    required this.enabled,
    required this.onTap,
    required this.onCommand,
  });
  final NotebookCatalogEntry entry;
  final NotePage? builtinPage;
  final LibraryRepository repository;
  final MediaService media;
  final bool selected, enabled;
  final VoidCallback onTap;
  final ValueChanged<String> onCommand;

  @override
  State<_ReusableCard> createState() => _ReusableCardState();
}

class _ReusableCardState extends State<_ReusableCard> {
  final _anchor = GlobalKey<NoteCardMenuAnchorState>();
  late Future<NotePage?> _cover = widget.builtinPage != null
      ? Future.value(widget.builtinPage)
      : widget.repository.loadNotebookCover(widget.entry.id);
  late final int _epoch = widget.repository.restoreEpoch;

  Future<void> _openMenu() async {
    if (!widget.enabled || widget.builtinPage != null) return;
    final entries = <PopupMenuEntry<String>>[
      const PopupMenuItem(value: 'rename', child: Text('重命名')),
      PopupMenuItem(
        value: 'delete',
        child: Text('删除', style: noteDestructiveTextStyleFor(context)),
      ),
    ];
    final index = await _anchor.currentState?.openMenu<String>(
      entries: entries,
      label: widget.entry.title,
    );
    if (!mounted ||
        !widget.enabled ||
        index == null ||
        _epoch != widget.repository.restoreEpoch) {
      return;
    }
    final item = entries[index] as PopupMenuItem<String>;
    widget.onCommand(item.value!);
  }

  @override
  Widget build(BuildContext context) => NoteCardMenuAnchor(
    key: _anchor,
    child: Focus(
      onKeyEvent: (_, event) {
        if (event is KeyDownEvent &&
            (event.logicalKey == LogicalKeyboardKey.contextMenu ||
                (event.logicalKey == LogicalKeyboardKey.f10 &&
                    HardwareKeyboard.instance.isShiftPressed))) {
          unawaited(_openMenu());
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: GestureDetector(
        onSecondaryTap: widget.enabled ? _openMenu : null,
        onLongPressEnd: widget.enabled ? (_) => _openMenu() : null,
        child: Semantics(
          selected: widget.selected,
          button: true,
          label: widget.entry.title,
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: widget.enabled ? widget.onTap : null,
              borderRadius: BorderRadius.circular(8),
              child: Padding(
                padding: _ReusableCard.inset,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      height: _ReusableCard.previewHeight,
                      child: FutureBuilder<NotePage?>(
                        future: _cover,
                        initialData: widget.builtinPage,
                        builder: (context, snapshot) {
                          final page = snapshot.data;
                          if (snapshot.hasError) {
                            return IconButton(
                              tooltip: '重试预览',
                              onPressed: () => setState(() {
                                _cover = widget.repository.loadNotebookCover(
                                  widget.entry.id,
                                );
                              }),
                              icon: const Icon(LucideIcons.rotateCw, size: 20),
                            );
                          }
                          if (page == null ||
                              _epoch != widget.repository.restoreEpoch) {
                            return const Center(
                              child: SizedBox.square(
                                dimension: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              ),
                            );
                          }
                          return LayoutBuilder(
                            builder: (context, bounds) {
                              final scale = math.min(
                                bounds.maxWidth / page.width,
                                bounds.maxHeight / page.height,
                              );
                              return Center(
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 220),
                                  foregroundDecoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(6),
                                    border: Border.all(
                                      color: widget.selected
                                          ? NoteGlassSurface.accentOf(context)
                                          : Colors.transparent,
                                      width: 2,
                                    ),
                                  ),
                                  width: page.width * scale,
                                  height: page.height * scale,
                                  child: ClipRRect(
                                    borderRadius: BorderRadius.circular(6),
                                    child:
                                        widget.builtinPage != null &&
                                            widget.entry.id ==
                                                builtinSnowNightTemplateId
                                        ? Image.asset(
                                            builtinSnowNightAsset,
                                            fit: BoxFit.contain,
                                          )
                                        : PageThumbnail(
                                            page: page,
                                            media: widget.media,
                                          ),
                                  ),
                                ),
                              );
                            },
                          );
                        },
                      ),
                    ),
                    const SizedBox(height: _ReusableCard.titleGap),
                    Tooltip(
                      message: widget.entry.title,
                      triggerMode: TooltipTriggerMode.manual,
                      child: Text(
                        widget.entry.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: const TextStyle(fontSize: 16, height: 1.4),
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
