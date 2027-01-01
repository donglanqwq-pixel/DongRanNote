part of 'library_screen.dart';

/// Only the explicitly chosen, committed page leaves this local workspace.
class _RelayPageChoice extends StatefulWidget {
  const _RelayPageChoice({
    required this.repository,
    required this.entry,
    required this.ended,
    required this.cancel,
    required this.onSendPage,
  });

  final LibraryRepository repository;
  final NotebookCatalogEntry entry;
  final Future<void> ended;
  final VoidCallback cancel;
  final Future<void> Function(NotePage) onSendPage;

  @override
  State<_RelayPageChoice> createState() => _RelayPageChoiceState();
}

class _RelayPageChoiceState extends State<_RelayPageChoice> {
  late final _epoch = widget.repository.restoreEpoch;
  late final _media = MediaService(widget.repository);
  final _blank = <int>{};
  NotePage? _selected;
  bool _expired = false, _sending = false, _dismissed = false;
  String? _error;
  ModalRoute<void>? _route;

  bool get _current =>
      !_expired &&
      widget.repository.restoreEpoch == _epoch &&
      identical(widget.repository.catalogEntry(widget.entry.id), widget.entry);

  @override
  void initState() {
    super.initState();
    widget.repository.addListener(_repositoryChanged);
    widget.ended.then((_) {
      _expired = true;
      if (mounted) _closeOwnDialog();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of<void>(context);
  }

  void _repositoryChanged() {
    if (!mounted || _current) return;
    setState(() {
      _selected = null;
      _error = '笔记已更新，请关闭后重新选页。';
    });
  }

  void _closeOwnDialog() {
    if (_dismissed) return;
    final route = _route;
    final navigator = route?.navigator;
    if (route == null || navigator == null || !route.isActive) return;
    _dismissed = true;
    if (route.isCurrent) {
      navigator.pop();
    } else {
      navigator.removeRoute(route);
    }
  }

  Future<void> _send() async {
    final page = _selected;
    if (_sending || !_current || page == null || page.isBlank) return;
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      // Re-read by the original catalog identity, never by a shifted page index.
      final index = widget.entry.pageIds.indexOf(page.id);
      if (index < 0) return;
      final committed = await widget.repository.readCatalogPage(
        widget.entry,
        index,
        shouldContinue: () => mounted && !_dismissed && _current,
      );
      if (!mounted || _dismissed || !_current || committed == null) return;
      if (committed.id != page.id || committed.isBlank) {
        setState(() {
          _selected = null;
          _error = '此页已不可用，请重新选页。';
        });
        return;
      }
      await widget.onSendPage(committed);
      if (mounted && !_expired) _closeOwnDialog();
    } catch (_) {
      if (mounted && !_expired) {
        setState(() => _error = '回传失败，请重试。');
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  void dispose() {
    _dismissed = true;
    widget.repository.removeListener(_repositoryChanged);
    _media.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final indices = [
      for (var i = 0; i < widget.entry.pageIds.length; i++)
        if (!_blank.contains(i)) i,
    ];
    return PopScope(
      canPop: !_sending,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && _sending) widget.cancel();
      },
      child: NoteDialog(
        title: widget.entry.title,
        width: 540,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_current && indices.isNotEmpty)
              SizedBox(
                height: math.min(420, MediaQuery.sizeOf(context).height * .48),
                child: ListView.builder(
                  key: const ValueKey('relay-page-list'),
                  itemCount: indices.length,
                  itemBuilder: (context, position) {
                    final index = indices[position];
                    return _RelayPageTile(
                      key: ValueKey(
                        'relay-page-${widget.entry.pageIds[index]}',
                      ),
                      repository: widget.repository,
                      entry: widget.entry,
                      index: index,
                      media: _media,
                      active: () => mounted && !_dismissed && _current,
                      selected: _selected?.id == widget.entry.pageIds[index],
                      enabled: !_sending,
                      onBlank: () {
                        if (mounted && _current) {
                          setState(() => _blank.add(index));
                        }
                      },
                      onSelected: (page) => setState(() {
                        _selected = page;
                        _error = null;
                      }),
                    );
                  },
                ),
              )
            else if (_current)
              const Text('这本笔记没有可回传的页面。'),
            if (_error case final error?)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(error),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: _sending ? widget.cancel : _closeOwnDialog,
            child: Text(_sending ? '取消回传' : '取消选页'),
          ),
          FilledButton(
            key: const ValueKey('relay-send-page'),
            onPressed: _sending || !_current || _selected == null
                ? null
                : _send,
            child: _sending
                ? const SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('回传此页'),
          ),
        ],
      ),
    );
  }
}

class _RelayPageTile extends StatefulWidget {
  const _RelayPageTile({
    super.key,
    required this.repository,
    required this.entry,
    required this.index,
    required this.media,
    required this.active,
    required this.selected,
    required this.enabled,
    required this.onBlank,
    required this.onSelected,
  });

  final LibraryRepository repository;
  final NotebookCatalogEntry entry;
  final int index;
  final MediaService media;
  final bool Function() active;
  final bool selected, enabled;
  final VoidCallback onBlank;
  final ValueChanged<NotePage> onSelected;

  @override
  State<_RelayPageTile> createState() => _RelayPageTileState();
}

class _RelayPageTileState extends State<_RelayPageTile> {
  late Future<NotePage?> _page = _load();

  Future<NotePage?> _load() async {
    final page = await widget.repository.readCatalogPage(
      widget.entry,
      widget.index,
      shouldContinue: () => mounted && widget.active(),
    );
    if (page?.isBlank == true && mounted && widget.active()) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.active()) widget.onBlank();
      });
    }
    return page;
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<NotePage?>(
    future: _page,
    builder: (context, snapshot) {
      final page = snapshot.data;
      if (page?.isBlank == true) return const SizedBox.shrink();
      final label = '第 ${widget.index + 1} 页';
      final accent = NoteGlassSurface.accentOf(context);
      return Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Semantics(
          selected: widget.selected,
          button: true,
          label: label,
          child: Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(8),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: page == null || !widget.enabled || !widget.active()
                  ? null
                  : () => widget.onSelected(page),
              child: Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: widget.selected ? accent : Colors.transparent,
                    width: 2,
                  ),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      height: 180,
                      child: page == null
                          ? Center(
                              child: snapshot.hasError
                                  ? TextButton.icon(
                                      onPressed: !widget.enabled
                                          ? null
                                          : () =>
                                                setState(() => _page = _load()),
                                      icon: const Icon(LucideIcons.rotateCcw),
                                      label: const Text('读取失败，重试'),
                                    )
                                  : const CircularProgressIndicator(),
                            )
                          : Center(
                              child: AspectRatio(
                                aspectRatio: page.width / page.height,
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(6),
                                  child: PageThumbnail(
                                    page: page,
                                    media: widget.media,
                                  ),
                                ),
                              ),
                            ),
                    ),
                    const SizedBox(height: 8),
                    Text(label),
                    SizedBox(
                      height: 24,
                      child: widget.selected
                          ? Icon(
                              LucideIcons.check,
                              size: 20,
                              color: NoteGlassSurface.accentForegroundOf(
                                context,
                              ),
                            )
                          : null,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}
