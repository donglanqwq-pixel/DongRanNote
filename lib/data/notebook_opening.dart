import '../core/models.dart';
import 'library_models.dart';

/// A verified opening page is deliberately separate from a complete notebook.
/// Only the repository may publish its remaining persisted pages.
class NotebookOpening {
  NotebookOpening({
    required this.entry,
    required this.notebook,
    required this.restoreEpoch,
    required this.initialPageId,
  });

  final NotebookCatalogEntry entry;
  final Notebook notebook;
  final int restoreEpoch;
  final String initialPageId;
  // Hydration requests neighbours by ID, not in storage order.
  late final _indices = {
    for (final (index, id) in entry.pageIds.indexed) id: index,
  };
  int indexOf(String id) => _indices[id] ?? -1;
  bool get complete => notebook.pages.length == entry.pageIds.length;
}
