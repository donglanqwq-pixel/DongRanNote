import 'dart:math' as math;
import 'dart:ui';

import 'models.dart';

/// The source (PDF, image or typeset manuscript) never changes dimensions
/// when a fold opens. Only the vertical translation of each strip changes.
typedef PaperBand = ({double sourceTop, double sourceBottom, double offset});
typedef _Hidden = ({int slot, NoteObject object});

extension PaperSpace on NotePage {
  String get faceId => faces.isEmpty ? 'base' : faces[activeFace].id;
  String get faceName => faces.isEmpty ? '纸面 1' : faces[activeFace].name;

  NotePage addFace() {
    final list = faces.isEmpty
        ? [PaperFace(id: 'base', name: faceName)]
        : faces.toList();
    list[activeFace] = list[activeFace].copyWith(objects: objects);
    var number = list.length + 1;
    while (list.any((face) => face.name == '纸面 $number')) {
      number++;
    }
    list.add(PaperFace(id: newId('face'), name: '纸面 $number'));
    return copyWith(
      faces: list,
      activeFace: list.length - 1,
      objects: const [],
      automaticBlank: false,
    );
  }

  NotePage switchFace(int index) {
    if (index == activeFace) return this;
    final list = faces.toList();
    final target = list[index];
    list[activeFace] = list[activeFace].copyWith(objects: objects);
    list[index] = target.copyWith(objects: const []);
    return copyWith(faces: list, activeFace: index, objects: target.objects);
  }

  NotePage renameFace(String name) {
    name = name.trim();
    if (name.isEmpty || name == faceName) return this;
    if (faces.any((face) => face.name == name)) {
      throw const FormatException('此页已有同名纸面');
    }
    final list = faces.isEmpty
        ? [PaperFace(id: 'base', name: name)]
        : (faces.toList()
            ..[activeFace] = faces[activeFace].copyWith(name: name));
    return copyWith(faces: list, automaticBlank: false);
  }

  NotePage removeActiveFace() {
    if (faces.length < 2) return this;
    final list = faces.toList()..removeAt(activeFace);
    final index = math.min(activeFace, list.length - 1);
    final target = list[index];
    list[index] = target.copyWith(objects: const []);
    final plain =
        list.length == 1 && target.id == 'base' && target.name == '纸面 1';
    return copyWith(
      faces: plain ? const [] : list,
      activeFace: index,
      objects: target.objects,
      folds: [
        for (final fold in folds)
          if (fold.hidden.containsKey(faceId))
            fold.copyWith(hidden: {...fold.hidden}..remove(faceId))
          else
            fold,
      ],
    );
  }

  Iterable<PaperBand> get paperBands sync* {
    var start = 0.0, offset = 0.0;
    for (final fold in folds) {
      if (fold.collapsed) continue;
      if (fold.y > start) {
        yield (sourceTop: start, sourceBottom: fold.y, offset: offset);
      }
      start = fold.y;
      offset += fold.extent;
    }
    if (start < height - offset) {
      yield (sourceTop: start, sourceBottom: height - offset, offset: offset);
    }
  }

  Iterable<({PaperFold fold, double top})> get creases sync* {
    var offset = 0.0;
    for (final fold in folds) {
      yield (fold: fold, top: fold.y + offset);
      if (!fold.collapsed) offset += fold.extent;
    }
  }

  double displayY(double sourceY) {
    var y = sourceY;
    for (final f in folds) {
      if (f.y > sourceY) break;
      if (!f.collapsed) y += f.extent;
    }
    return y;
  }

  /// A real paper resize acts on the original, not on the accumulated gaps.
  /// Keep source annotations in points. A solution written in an insert
  /// follows its crease, including when that crease is currently closed.
  NotePage resizeSource(double width, double height) {
    if (sourceHeight == height || folds.isEmpty) {
      return copyWith(
        width: width,
        height: height + (this.height - sourceHeight),
      );
    }
    _checkRoom(height - sourceHeight);
    final ratio = height / sourceHeight;
    final next = [
      for (final fold in folds)
        fold.copyWith(y: math.min(height, fold.y * ratio)),
    ];
    double displacement(double y) {
      var offset = 0.0;
      for (final (index, fold) in folds.indexed) {
        if (fold.collapsed) continue;
        if (y < fold.y + offset) break;
        if (y < fold.y + offset + fold.extent) return next[index].y - fold.y;
        offset += fold.extent;
      }
      final source = y - offset;
      var dy = -offset;
      for (final fold in next) {
        if (fold.y > source) break;
        if (!fold.collapsed) dy += fold.extent;
      }
      return dy;
    }

    return _reposition(
      next,
      height + (this.height - sourceHeight),
      (_, items) => [
        for (final o in items) _move(o, displacement(o.center.dy)),
      ],
    ).copyWith(width: width);
  }

  /// For PDF tile requests. If the viewport is entirely inside the writing
  /// space there is no source region to rasterize.
  Rect sourceRegion(Rect region) {
    if (folds.isEmpty) return region;
    Rect? result;
    for (final band in paperBands) {
      final a = math.max(band.sourceTop, region.top - band.offset);
      final b = math.min(band.sourceBottom, region.bottom - band.offset);
      if (b <= a) continue;
      final part = Rect.fromLTRB(region.left, a, region.right, b);
      result = result?.expandToInclude(part) ?? part;
    }
    return result ?? Rect.zero;
  }

  /// Fold coordinates are relative to the original sheet, not to the first
  /// fold that happened to be opened. A drag in a gap extends the same gap.
  NotePage insertFold(double at, double extent) {
    if (!at.isFinite || !extent.isFinite || extent <= 0) return this;
    final y = at.clamp(0.0, height);
    var sourceY = y;
    for (final (:fold, :top) in creases) {
      if (y < top) break;
      if (y <= top + (fold.collapsed ? 0.0 : fold.extent)) {
        return fold.collapsed
            ? toggleFold(fold.id)
            : _growFold(fold, top, extent);
      }
      if (!fold.collapsed) sourceY -= fold.extent;
    }
    _checkRoom(extent);
    final fold = PaperFold(
      id: newId('fold'),
      y: sourceY.clamp(0.0, sourceHeight),
      extent: extent,
    );
    return _shift(
      y,
      extent,
      [...folds, fold]..sort((a, b) => a.y.compareTo(b.y)),
    );
  }

  void _checkRoom(double extra) {
    if (height +
            extra +
            folds.fold<double>(0, (s, f) => s + (f.collapsed ? f.extent : 0)) >
        20000) {
      throw const FormatException('展开后超过纸张高度上限，请缩短书写区或新建一页');
    }
  }

  NotePage _growFold(PaperFold fold, double top, double extra) {
    _checkRoom(extra);
    return _shift(top + fold.extent, extra, [
      for (final f in folds)
        if (f == fold) f.copyWith(extent: fold.extent + extra) else f,
    ]);
  }

  /// Extend once, at stroke commit. Never run layout or move an existing
  /// stroke between pointer samples. Growth is optional at the page limit.
  NotePage makeInkRoom(NoteObject ink) {
    if (folds.isEmpty) return this;
    final y = ink.center.dy;
    for (final (:fold, :top) in creases) {
      if (y < top) break;
      if (fold.collapsed) continue;
      final bottom = top + fold.extent;
      if (y >= bottom) continue;
      if (ink.position.dy + ink.height < bottom - 24) break;
      final remaining =
          20000 -
          height -
          folds.fold<double>(0, (s, f) => s + (f.collapsed ? f.extent : 0));
      if (remaining >= 24) {
        return _growFold(fold, top, math.min(120, remaining));
      }
      break;
    }
    return this;
  }

  NotePage _shift(double y, double amount, List<PaperFold> next) =>
      _reposition(next, height + amount, (_, items) {
        List<NoteObject>? shifted;
        for (var i = 0; i < items.length; i++) {
          if (items[i].center.dy < y) continue;
          (shifted ??= items.toList())[i] = _move(items[i], amount);
        }
        return shifted ?? items;
      });

  NotePage _reposition(
    List<PaperFold> next,
    double newHeight,
    List<NoteObject> Function(String, List<NoteObject>) change,
  ) {
    final visible = change(faceId, objects);
    List<PaperFace>? others;
    for (var i = 0; i < faces.length; i++) {
      if (i == activeFace) continue;
      final face = faces[i];
      final moved = change(face.id, face.objects);
      if (!identical(moved, face.objects)) {
        (others ??= faces.toList())[i] = face.copyWith(objects: moved);
      }
    }
    return copyWith(
      height: newHeight,
      objects: visible,
      faces: others,
      folds: next,
      automaticBlank: false,
    );
  }

  NotePage toggleFold(String id) {
    final (:fold, :top) = creases.firstWhere((item) => item.fold.id == id);
    final next = folds.toList();
    final index = next.indexOf(fold);
    final delta = fold.extent;
    // A slot is relative to the complete stack, even if a different gap
    // was already hidden. This lets the user reopen folds in any order.
    List<int> occupied(String face) => [
      for (final f in folds)
        if (f != fold)
          for (final entry in f.hidden[face] ?? const <_Hidden>[]) entry.slot,
    ]..sort();
    if (fold.collapsed) {
      next[index] = fold.copyWith(collapsed: false, hidden: const {});
      return _reposition(next, height + delta, (face, items) {
        final out = <NoteObject>[];
        final slots = occupied(face);
        var offset = 0, live = 0;
        NoteObject reveal(NoteObject o) =>
            o.center.dy < top ? o : _move(o, delta);
        for (final saved in fold.hidden[face] ?? const <_Hidden>[]) {
          while (offset < slots.length && slots[offset] < saved.slot) {
            offset++;
          }
          while (out.length + offset < saved.slot && live < items.length) {
            out.add(reveal(items[live++]));
          }
          out.add(_move(saved.object, top));
        }
        while (live < items.length) {
          out.add(reveal(items[live++]));
        }
        return out;
      });
    }
    final hidden = <String, List<_Hidden>>{};
    List<NoteObject> close(String face, List<NoteObject> items) {
      final out = <NoteObject>[];
      final slots = occupied(face);
      var offset = 0;
      for (final (i, o) in items.indexed) {
        final y = o.center.dy;
        if (y >= top && y < top + delta) {
          while (offset < slots.length && slots[offset] <= i + offset) {
            offset++;
          }
          (hidden[face] ??= []).add((slot: i + offset, object: _move(o, -top)));
        } else {
          out.add(y < top ? o : _move(o, -delta));
        }
      }
      return out;
    }

    final visible = close(faceId, objects);
    final others = [
      for (final (i, face) in faces.indexed)
        if (i == activeFace)
          face
        else
          face.copyWith(objects: close(face.id, face.objects)),
    ];
    next[index] = fold.copyWith(collapsed: true, hidden: hidden);
    return copyWith(
      height: height - delta,
      objects: visible,
      faces: others,
      folds: next,
    );
  }

  NotePage removeEmptyFold(String id) {
    final fold = folds.firstWhere((f) => f.id == id);
    final closed = fold.collapsed ? this : toggleFold(id);
    if (closed.folds.firstWhere((f) => f.id == id).hidden.isNotEmpty) {
      throw const FormatException('书写区还有内容，可先收起折痕');
    }
    return closed.copyWith(
      folds: closed.folds.where((f) => f.id != id).toList(),
    );
  }

  NotePage withFoldsExpanded(bool expanded) {
    var result = this;
    for (final fold in expanded ? folds.reversed : folds) {
      if (fold.collapsed == expanded) result = result.toggleFold(fold.id);
    }
    return result;
  }
}

NoteObject _move(NoteObject object, double dy) => dy == 0
    ? object
    : object.copyWith(position: object.position.translate(0, dy));
