import 'dart:async';

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../data/note_search.dart';
import 'note_menu.dart';

/// The owner supplies a fresh cancellable stream for a query or document change.
/// Results arrive page by page; a damaged page does not replace useful matches.
class NoteSearchResults extends StatefulWidget {
  const NoteSearchResults({
    super.key,
    required this.query,
    required this.identity,
    required this.search,
    required this.onSelected,
    this.onSearchStarted,
    this.showNotebook = true,
    this.notebookPath,
    this.leading = const [],
  });
  final String query;
  final Object identity;
  final Stream<NoteSearchUpdate> Function(bool Function() active) search;
  final void Function(List<NoteSearchHit> hits, int index) onSelected;

  /// The library can select these results without running PDF/OCR a second
  /// time. A superseded query completes with null, never with partial results.
  final ValueChanged<Future<Set<String>?>>? onSearchStarted;
  final bool showNotebook;
  final String Function(String id)? notebookPath;
  final List<Widget> leading;

  @override
  State<NoteSearchResults> createState() => _NoteSearchResultsState();
}

class _NoteSearchResultsState extends State<NoteSearchResults> {
  int _generation = 0;
  final _hits = <NoteSearchHit>[];
  final _issues = <String>[];
  bool _running = false;
  Timer? _debounce;
  Completer<Set<String>?>? _matchingNotes;

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void didUpdateWidget(covariant NoteSearchResults oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.query != widget.query ||
        oldWidget.identity != widget.identity) {
      _start();
    }
  }

  void _start() {
    final generation = ++_generation;
    _debounce?.cancel();
    _matchingNotes?.complete(null);
    _matchingNotes = null;
    _hits.clear();
    _issues.clear();
    _running = widget.query.trim().isNotEmpty;
    if (!_running) return;
    if (widget.onSearchStarted != null) {
      final matches = _matchingNotes = Completer<Set<String>?>();
      widget.onSearchStarted!(matches.future);
    }
    _debounce = Timer(const Duration(milliseconds: 180), () async {
      bool active() => mounted && generation == _generation;
      try {
        await for (final update in widget.search(active)) {
          if (!active()) return;
          setState(() {
            _hits.addAll(update.hits);
            if (update.issue != null) _issues.add(update.issue!);
          });
        }
      } catch (error) {
        if (active()) setState(() => _issues.add('$error'));
      } finally {
        if (active()) {
          _matchingNotes?.complete({for (final hit in _hits) hit.noteId});
          _matchingNotes = null;
          setState(() => _running = false);
        }
      }
    });
  }

  @override
  void dispose() {
    _generation++;
    _matchingNotes?.complete(null);
    _debounce?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = NoteGlassSurface.foregroundOf(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_running)
          const LinearProgressIndicator(minHeight: 2)
        else
          const SizedBox(height: 2),
        if (_hits.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: Text('${_hits.length} 处匹配'),
          ),
        if (_issues.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Row(
              children: [
                const Icon(LucideIcons.circleAlert, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Tooltip(
                    message: _issues.join('\n'),
                    child: Text('${_issues.length} 处内容未能读取'),
                  ),
                ),
                IconButton(
                  tooltip: '重试搜索',
                  onPressed: () => setState(_start),
                  icon: const Icon(LucideIcons.rotateCw),
                ),
              ],
            ),
          ),
        Expanded(
          child: _hits.isEmpty && widget.leading.isEmpty && !_running
              ? Center(
                  child: Text(
                    widget.query.trim().isEmpty ? '输入关键词' : '未找到匹配内容',
                  ),
                )
              : ListView.builder(
                  key: const ValueKey('note-search-results'),
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  itemCount: widget.leading.length + _hits.length,
                  itemBuilder: (context, index) {
                    if (index < widget.leading.length) {
                      return widget.leading[index];
                    }
                    final hitIndex = index - widget.leading.length;
                    final hit = _hits[hitIndex];
                    final excerpt = hit.excerpt;
                    return ListTile(
                      key: ValueKey('search-hit-$hitIndex'),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 6,
                      ),
                      leading: Icon(switch (hit.source) {
                        NoteSearchSource.title => LucideIcons.notebook,
                        NoteSearchSource.text => LucideIcons.type,
                        NoteSearchSource.pdf => LucideIcons.fileText,
                        NoteSearchSource.ocr => LucideIcons.scanText,
                      }, size: 20),
                      title: Text(
                        widget.showNotebook ? hit.noteTitle : hit.location,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (widget.showNotebook)
                              Text(
                                widget.notebookPath == null
                                    ? hit.location
                                    : '${hit.location} · ${widget.notebookPath!(hit.noteId)}',
                                style: TextStyle(
                                  color: color.withValues(alpha: .75),
                                ),
                              ),
                            Text.rich(
                              TextSpan(
                                children: [
                                  TextSpan(
                                    text: excerpt.text.substring(
                                      0,
                                      excerpt.start,
                                    ),
                                  ),
                                  TextSpan(
                                    text: excerpt.text.substring(
                                      excerpt.start,
                                      excerpt.end,
                                    ),
                                    style: TextStyle(
                                      fontWeight: FontWeight.w700,
                                      color:
                                          NoteGlassSurface.accentForegroundOf(
                                            context,
                                          ),
                                    ),
                                  ),
                                  TextSpan(
                                    text: excerpt.text.substring(excerpt.end),
                                  ),
                                ],
                              ),
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                      onTap: () =>
                          widget.onSelected(List.unmodifiable(_hits), hitIndex),
                    );
                  },
                ),
        ),
      ],
    );
  }
}
