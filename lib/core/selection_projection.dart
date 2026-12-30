part of 'editor_controller.dart';

/// Keep only cross-object relationships and IDs that could shadow a
/// synthetic selection address. Ordinary ungrouped strokes need no entry.
class _PageRelations {
  _PageRelations(List<NoteObject> objects) {
    for (final object in objects) {
      if (object.groupId != null || object.crossPageId != null) {
        members.add(object);
      }
      final id = object.id;
      if (id.startsWith('selection:') || id.startsWith(':')) {
        reservedViewIds.add(id);
      }
    }
  }
  final members = <NoteObject>[];
  final reservedViewIds = <String>[];
}

extension _SelectionPage on NotePage {
  // Object lists are immutable and shared across metadata changes. They
  // also bound the lifetime of these independent, lazily derived values.
  static final _bounds = Expando<Rect>();
  static final _relations = Expando<_PageRelations>();
  Rect get contentBounds => _bounds[objects] ??= unionBounds(objects)!;
  _PageRelations get relations =>
      _relations[objects] ??= _PageRelations(objects);
}

/// An affine change in selection coordinates, shared by local and continuous
/// editing. Only the latter needs an extra translation to document space.
class _SelectionTransform {
  const _SelectionTransform(
    this.delta,
    this.scale,
    this.scaleX,
    this.scaleY,
    this.axisRotation,
    this.rotation,
  );
  final Offset delta;
  final double scale, scaleX, scaleY, axisRotation, rotation;

  bool get valid =>
      delta.isFinite &&
      scale.isFinite &&
      scale > 0 &&
      scaleX.isFinite &&
      scaleX > 0 &&
      scaleY.isFinite &&
      scaleY > 0 &&
      axisRotation.isFinite &&
      rotation.isFinite;
  bool get _translation =>
      scale == 1 && scaleX == 1 && scaleY == 1 && rotation == 0;
  bool get isIdentity => _translation && delta == Offset.zero;

  NoteObject apply(
    NoteObject object,
    Offset origin, {
    String? id,
    Offset offset = Offset.zero,
  }) {
    if (_translation) {
      return object.copyWith(
        id: id,
        position: object.position + delta + offset,
      );
    }
    final local = rotateOffset(object.center - origin, -axisRotation);
    final center =
        origin +
        rotateOffset(
          Offset(local.dx * scale * scaleX, local.dy * scale * scaleY),
          axisRotation + rotation,
        ) +
        delta;
    return object.copyWith(
      id: id,
      position: center - Offset(object.width / 2, object.height / 2) + offset,
      scaleX:
          object.scaleX.sign *
          (object.scaleX.abs() * scale * scaleX).clamp(.01, 100),
      scaleY:
          object.scaleY.sign *
          (object.scaleY.abs() * scale * scaleY).clamp(.01, 100),
      rotation: object.rotation + rotation,
    );
  }
}

/// A single, read-only selection in the focused sheet's coordinate system.
/// The canvas, handles and toolbars read the same measured objects.
class EditorSelection {
  EditorSelection._(this._records, this._pageId, this._revision);
  final List<_Selected> _records;
  final String _pageId;
  final int _revision;

  late final List<NoteObject> objects = List.unmodifiable(
    _records.map((record) => record.view),
  );
  late final bool canTransform =
      objects.isNotEmpty && objects.every((o) => !o.locked);
  late final Rect? bounds = selectionBoundsOf(objects);
  late final Rect? editableBounds = canTransform
      ? bounds
      : selectionBoundsOf(objects.where((o) => !o.locked));

  // Retain the rotated selection frame on commit and on color-only changes.
  bool sameGeometry(EditorSelection? previous) {
    if (identical(previous, this)) return true;
    if (previous == null ||
        previous._pageId != _pageId ||
        previous._revision != _revision ||
        objects.length != previous.objects.length) {
      return false;
    }
    for (final (i, object) in objects.indexed) {
      final old = previous.objects[i];
      if (identical(old, object)) continue;
      if (old.id != object.id ||
          old.type != object.type ||
          old.locked != object.locked ||
          old.position != object.position ||
          old.size != object.size ||
          old.rotation != object.rotation ||
          old.scaleX != object.scaleX ||
          old.scaleY != object.scaleY ||
          old.strokeWidth != object.strokeWidth ||
          object.type == ObjectType.ink && !object.hasSameInkGeometry(old)) {
        return false;
      }
    }
    return true;
  }
}

/// Dragging, alignment and distribution all replace complete logical objects.
/// Index their original views once; every frame only rebuilds papers that
/// actually lose or receive a view. Untouched papers retain their identities.
class _PageProjection {
  _PageProjection(this.layout, this.records) {
    final pages = layout.pages;
    final candidates = <String, int>{};
    for (final r in records) {
      final link = r.object.crossPageId;
      if (link == null) {
        candidates[r.object.id] = r.pageIndex;
      } else {
        _linked[link] = {};
      }
    }
    for (final (i, page) in pages.indexed) {
      for (final object in page.objects) {
        final link = object.crossPageId;
        if (link != null) {
          _linked[link]?[i] = object;
          candidates.remove(link);
        }
        final id = object.id;
        if (candidates[id] case final owner? when owner != i) {
          candidates.remove(id);
        }
      }
    }
    // An unlinked object's ID may already name another page's object or
    // logical link. Allocate a distinct link once, not on every pointer move.
    for (final r in records) {
      final id = r.object.id;
      _links[r] =
          r.object.crossPageId ??
          (candidates.containsKey(id) ? id : newId('cross'));
    }
  }

  final ContinuousPageLayout layout;
  final List<_Selected> records;
  late final center = unionBounds(records.map((r) => r.view))!.center;
  final _linked = <String, Map<int, NoteObject>>{};
  final _links = <_Selected, String>{};
  final _reserved = <int, Set<String>>{};

  String _newViewId(
    int index,
    String link,
    bool preview,
    Map<String, NoteObject?> changes,
  ) {
    final page = layout.pages[index];
    final reserved = _reserved[index] ??= page.objects.map((o) => o.id).toSet();
    var id = preview && !link.contains('@') ? '$link@${page.id}' : newId('obj');
    while (reserved.contains(id) || changes.containsKey(id)) {
      id = newId('obj');
    }
    return id;
  }

  ({List<NotePage> pages, Map<String, Set<String>> selection}) project(
    Map<String, Set<String>> selection,
    NoteObject Function(_Selected) toDocument, {
    bool preview = false,
  }) {
    final pages = layout.pages;
    final projected = pages.toList();
    final selected = {
      for (final e in selection.entries) e.key: Set.of(e.value),
    };
    // A null value removes a slot. A replacement keeps its paint order.
    final edits = <int, Map<String, NoteObject?>>{};
    void select(int i, String id) => (selected[pages[i].id] ??= {}).add(id);
    for (final r in records) {
      final owner = r.pageIndex;
      final originals = _linked[r.object.crossPageId] ?? {owner: r.object};
      if (originals.values.any((o) => o.locked)) continue;
      final global = toDocument(r);
      final targets = layout.visiblePages(objectBounds(global), margin: 0);
      if (targets.isEmpty) {
        // Fully outside the paper: keep every original and its old slot.
        for (final e in originals.entries) {
          select(e.key, e.value.id);
        }
        continue;
      }
      for (final e in originals.entries) {
        (edits[e.key] ??= {})[e.value.id] = null;
        selected[pages[e.key].id]?.remove(e.value.id);
      }
      final link = _links[r]!;
      for (final i in targets) {
        final changes = edits[i] ??= {};
        final id = originals[i]?.id ?? _newViewId(i, link, preview, changes);
        changes[id] = global.copyWith(
          id: id,
          crossPageId:
              preview || targets.length > 1 || r.object.crossPageId != null
              ? link
              : null,
          position: global.position - layout.offsetOf(i),
        );
        select(i, id);
      }
    }

    for (final entry in edits.entries) {
      final page = pages[entry.key], changes = entry.value;
      final objects = <NoteObject>[];
      for (final old in page.objects) {
        if (!changes.containsKey(old.id)) {
          objects.add(old);
        } else if (changes.remove(old.id) case final replacement?) {
          objects.add(replacement);
        }
      }
      objects.addAll(changes.values.whereType<NoteObject>());
      projected[entry.key] = page.copyWith(objects: objects);
    }
    return (pages: projected, selection: selected);
  }
}
