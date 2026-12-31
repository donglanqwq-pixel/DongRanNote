part of 'editor_controller.dart';

/// Built on request from the editor's existing undo snapshots. There is no
/// recorder, sampling hook or persistent operation log on the writing path.
class InkReplay {
  InkReplay._(this.current, this._saved, this._edits)
    : _ink = _saved.objects.where((o) => o.type == ObjectType.ink).toList();

  factory InkReplay(EditorController editor) {
    final current = editor.page;
    final recent = <({NotePage page, String label})>[];
    var saved = current;
    NotePage? sheet(Notebook book) {
      final index = editor.pageIndex;
      if (index < book.pages.length && book.pages[index].id == current.id) {
        return book.pages[index];
      }
      return book.pages.where((p) => p.id == current.id).firstOrNull;
    }

    for (final command in editor._undo.reversed) {
      final after = sheet(command.after.notebook);
      final before = sheet(command.before.notebook);
      if (after == null ||
          before == null ||
          before.faceId != current.faceId ||
          after.faceId != current.faceId ||
          before.size != current.size ||
          before.folds != current.folds ||
          before.background != current.background) {
        break;
      }
      if (identical(before.objects, after.objects)) continue;
      recent.add((page: after, label: command.label));
      saved = before;
    }
    return InkReplay._(current, saved, recent.reversed.toList());
  }

  final NotePage current, _saved;
  final List<NoteObject> _ink;
  final List<({NotePage page, String label})> _edits;

  int get length => _ink.length + _edits.length;
  int get existingStrokes => _ink.length;
  bool get hasInk =>
      _ink.isNotEmpty ||
      _edits.any((e) => e.page.objects.any((o) => o.type == ObjectType.ink));

  /// Older sheets carry point times but no eraser history. Keep the stored
  /// z-order and non-ink objects, and label this distinct from live edits.
  InkStep step(int index) {
    if (index == length) return InkStep(current, null, '当前纸面');
    if (index < _ink.length) {
      var n = 0;
      final before = _saved.copyWith(
        objects: [
          for (final item in _saved.objects)
            if (item.type != ObjectType.ink || n++ < index) item,
        ],
      );
      return InkStep(before, _ink[index], '已有笔迹 · 图层顺序');
    }
    final i = index - _ink.length;
    final before = i == 0 ? _saved : _edits[i - 1].page;
    final event = _edits[i];
    final objects = event.page.objects;
    final wasAdded =
        objects.length == before.objects.length + 1 &&
        objects.last.type == ObjectType.ink &&
        (before.objects.isEmpty ||
            identical(objects[objects.length - 2], before.objects.last));
    return InkStep(before, wasAdded ? objects.last : null, event.label);
  }

  /// Leave the existing answer intact. A fork must not reuse object or group
  /// identities from the other face, even when their sample lists are shared.
  NotePage branch(double point) {
    final index = point.floor();
    final frame = step(index);
    final groups = <String, String>{};
    final visible = [...frame.paper.objects, ?frame.partial(point - index)];
    return current.addFace().copyWith(
      objects: [
        for (final object in visible)
          object.copyWith(
            id: newId('object'),
            groupId: object.groupId == null
                ? null
                : groups.putIfAbsent(object.groupId!, () => newId('group')),
            crossPageId: null,
          ),
      ],
    );
  }
}

class InkStep {
  const InkStep(this.paper, this.stroke, this.label);
  final NotePage paper;
  final NoteObject? stroke;
  final String label;

  double get _duration {
    final samples = stroke?.points;
    if (samples == null || samples.isEmpty) return 0;
    return samples.last.time - samples.first.time;
  }

  Duration get playbackDuration => Duration(
    milliseconds: (_duration > 0 ? _duration.clamp(180, 2600) : 360).round(),
  );

  NoteObject? partial(double fraction) {
    final ink = stroke;
    if (fraction <= 0 || ink == null || ink.points.isEmpty) return null;
    final points = ink.points;
    if (fraction >= 1 || points.length == 1) return ink;
    var count = (fraction * points.length).ceil();
    if (_duration > 0) {
      final time = points.first.time + fraction * _duration;
      var low = 1, high = points.length;
      while (low < high) {
        final middle = (low + high) ~/ 2;
        if (points[middle].time <= time) {
          low = middle + 1;
        } else {
          high = middle;
        }
      }
      count = low;
    }
    return count == points.length
        ? ink
        : ink.copyWith(points: points.sublist(0, count));
  }
}
