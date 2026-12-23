import 'dart:math' as math;

import 'geometry.dart';
import 'models.dart';

/// A compact paper for a selection, including objects spanning source pages.
/// Selection views already share the current page's coordinate system.
NotePage captureMaterialPage(List<NoteObject> objects) {
  final bounds = unionBounds(objects);
  if (bounds == null) throw const FormatException('请先选择要保存的对象');
  final width = math.max(1.0, bounds.width);
  final height = math.max(1.0, bounds.height);
  if (width > 20000 || height > 20000) {
    throw const FormatException('素材范围超过页面尺寸上限，请缩小选区');
  }
  return NotePage(
    id: newId('page'),
    width: width,
    height: height,
    objects: [
      for (final object in objects)
        object.copyWith(
          position: object.position - bounds.topLeft,
          crossPageId: null,
        ),
    ],
  );
}

/// Copy a stored template into a new sheet owned by the destination notebook.
/// External links stay external; links to this template's sheet follow the copy.
NotePage instantiatePageTemplate(
  Notebook template, {
  required String destinationNoteId,
}) {
  if (template.kind != NotebookKind.template || template.pages.length != 1) {
    throw const FormatException('请选择整页模板');
  }
  final source = template.pages.single;
  final pageId = newId('page');
  final groups = <String, String>{};
  final crossPageIds = <String, String>{};
  return source.copyWith(
    id: pageId,
    automaticBlank: false,
    objects: [
      for (final object in source.objects)
        object.copyWith(
          id: newId('object'),
          groupId: object.groupId == null
              ? null
              : groups.putIfAbsent(object.groupId!, () => newId('group')),
          crossPageId: object.crossPageId == null
              ? null
              : crossPageIds.putIfAbsent(
                  object.crossPageId!,
                  () => newId('cross'),
                ),
          link: switch (object.link) {
            final link?
                when link.noteId == template.id && link.pageId == source.id =>
              NoteLink(
                noteId: destinationNoteId,
                pageId: pageId,
                region: link.region,
              ),
            _ => object.link,
          },
        ),
    ],
  );
}
