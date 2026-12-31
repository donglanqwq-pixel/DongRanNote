part of 'models.dart';

/// Non-active faces own their ordered visible objects; the active face uses
/// NotePage.objects so ordinary editing never scans the other answers.
class PaperFace {
  PaperFace({
    required this.id,
    required this.name,
    List<NoteObject> objects = const [],
  }) : objects = _freeze(objects) {
    _paperId(id);
  }
  final String id, name;
  final List<NoteObject> objects;
  PaperFace copyWith({String? id, String? name, List<NoteObject>? objects}) =>
      PaperFace(
        id: id ?? this.id,
        name: name ?? this.name,
        objects: objects ?? this.objects,
      );
}

class PaperFold {
  PaperFold({
    required this.id,
    required this.y,
    required this.extent,
    this.collapsed = false,
    Map<String, List<({int slot, NoteObject object})>> hidden = const {},
  }) : hidden = Map.unmodifiable({
         for (final e in hidden.entries) e.key: _freeze(e.value),
       }) {
    _paperId(id);
    if (!y.isFinite ||
        y < 0 ||
        !extent.isFinite ||
        extent <= 0 ||
        extent > 20000 ||
        (!collapsed && hidden.values.any((entries) => entries.isNotEmpty))) {
      throw const FormatException('折痕尺寸或隐藏状态无效');
    }
    for (final entries in hidden.values) {
      var last = -1;
      for (final entry in entries) {
        if (entry.slot < 0 || entry.slot <= last) {
          throw const FormatException('隐藏对象插槽无效');
        }
        last = entry.slot;
      }
    }
  }
  final String id;
  final double y, extent;
  final bool collapsed;
  final Map<String, List<({int slot, NoteObject object})>> hidden;
  PaperFold copyWith({
    String? id,
    double? y,
    double? extent,
    bool? collapsed,
    Map<String, List<({int slot, NoteObject object})>>? hidden,
  }) => PaperFold(
    id: id ?? this.id,
    y: y ?? this.y,
    extent: extent ?? this.extent,
    collapsed: collapsed ?? this.collapsed,
    hidden: hidden ?? this.hidden,
  );
}

void _paperId(String id) {
  if (id.isEmpty || id.length > 256) throw const FormatException('纸面或折痕标识无效');
}

Map<String, dynamic> _paperTopology(NotePage page) => {
  'visible': page.objects.length,
  'activeFace': page.activeFace,
  'faces': [
    for (final face in page.faces)
      {'id': face.id, 'name': face.name, 'count': face.objects.length},
  ],
  'folds': [
    for (final fold in page.folds)
      {
        'id': fold.id,
        'y': fold.y,
        'extent': fold.extent,
        'collapsed': fold.collapsed,
        'hidden': {
          for (final e in fold.hidden.entries)
            e.key: [for (final item in e.value) item.slot],
        },
      },
  ],
};

({
  List<NoteObject> objects,
  List<PaperFace> faces,
  int activeFace,
  List<PaperFold> folds,
})
_readPaper(
  Object? value,
  List<NoteObject> stored, {
  required bool metadataOnly,
}) {
  if (value == null) {
    return (objects: stored, faces: const [], activeFace: 0, folds: const []);
  }
  if (value is! Map) throw const FormatException('纸面结构无效');
  var at = 0, total = 0;
  List<NoteObject> take(Object? count) {
    if (count is! int || count < 0 || count > 20000) {
      throw const FormatException('纸面对象计数无效');
    }
    total += count;
    if (total > 20000) throw const FormatException('纸面对象数量超限');
    if (metadataOnly) return const [];
    if (at + count > stored.length) throw const FormatException('纸面对象缺失');
    final result = stored.sublist(at, at + count);
    at += count;
    return result;
  }

  final objects = take(value['visible']);
  final rawFaces = value['faces'], rawFolds = value['folds'];
  if (rawFaces is! List ||
      rawFaces.length > 20000 ||
      rawFolds is! List ||
      rawFolds.length > 20000) {
    throw const FormatException('纸面或折痕列表无效');
  }
  final active = value['activeFace'];
  if (active is! int ||
      active < 0 ||
      (rawFaces.isEmpty ? active != 0 : active >= rawFaces.length) ||
      (rawFaces.isNotEmpty && rawFaces[active]['count'] != 0)) {
    throw const FormatException('活动纸面无效或重复保存正文');
  }
  final faces = [
    for (final raw in rawFaces)
      PaperFace(
        id: raw['id'] as String,
        name: raw['name'] as String,
        objects: take(raw['count']),
      ),
  ];
  final folds = <PaperFold>[];
  for (final raw in rawFolds) {
    final hidden = <String, List<({int slot, NoteObject object})>>{};
    final entries = raw['hidden'];
    if (entries is! Map) throw const FormatException('折痕隐藏内容无效');
    for (final e in entries.entries) {
      if (e.key is! String || e.value is! List) {
        throw const FormatException('折痕隐藏内容无效');
      }
      final slots = e.value as List;
      if (raw['collapsed'] != true && slots.isNotEmpty) {
        throw const FormatException('展开折痕不能存隐藏正文');
      }
      // Check slots even when reading only the metadata.
      var last = -1;
      for (final slot in slots) {
        if (slot is! int || slot < 0 || slot <= last) {
          throw const FormatException('隐藏对象插槽无效');
        }
        last = slot;
      }
      final objects = take(slots.length);
      hidden[e.key as String] = [
        for (var i = 0; i < objects.length; i++)
          (slot: slots[i] as int, object: objects[i]),
      ];
    }
    folds.add(
      PaperFold(
        id: raw['id'] as String,
        y: finiteNumber(raw['y'], -1),
        extent: finiteNumber(raw['extent'], -1),
        collapsed: raw['collapsed'] as bool,
        hidden: hidden,
      ),
    );
  }
  if (!metadataOnly && at != stored.length) {
    throw const FormatException('纸面包含未归属对象');
  }
  return (
    objects: objects,
    faces: faces,
    activeFace: value['activeFace'] as int,
    folds: folds,
  );
}
