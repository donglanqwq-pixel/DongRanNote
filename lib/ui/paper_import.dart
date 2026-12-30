import 'dart:typed_data';
import 'dart:ui';

import 'package:file_picker/file_picker.dart';

import '../core/models.dart';
import '../data/image_import.dart';
import '../data/media_service.dart';
import '../platform/incoming_file.dart';

const _imageExtensions = ['png', 'jpg', 'jpeg', 'webp', 'bmp'];

/// Check the entire selection before opening a crop dialog or storing assets.
Future<List<IncomingFile>> pickNoteFiles(
  String type, {
  bool multiple = true,
}) async {
  final selection = await FilePicker.platform.pickFiles(
    type: FileType.custom,
    allowedExtensions: switch (type) {
      'native' => ['dlnote'],
      'backup' => ['dlbackup'],
      'pdf' => ['pdf'],
      'image' => _imageExtensions,
      _ => throw ArgumentError.value(type),
    },
    allowMultiple: multiple,
    withData: true,
  );
  if (selection == null) return const [];
  return [
    for (final file in selection.files)
      IncomingFile(
        name: file.name,
        bytes: file.bytes ?? (throw const FormatException('无法读取所选文件')),
      ),
  ];
}

NotePage imagePage(NoteObject image) => NotePage(
  id: newId('page'),
  width: image.width,
  height: image.height,
  background: PageBackground(
    kind: BackgroundKind.image,
    assetId: image.assetId,
    crop: image.crop,
  ),
);

/// A file selection creates a single notebook or a single undoable insertion.
/// An abandoned crop skips just that image; a changed target cancels the batch.
Future<PaperImportResult?> importPaperFiles(
  MediaService media,
  List<IncomingFile> files, {
  required bool images,
  required bool Function() valid,
  required Future<Rect?> Function(Uint8List) crop,
}) async {
  final pages = <NotePage>[];
  final chapters = <NoteChapter>[];
  final warnings = <String>[];
  for (final file in files) {
    if (!valid()) return null;
    if (images) {
      final prepared = await prepareImageImport(file.bytes, file.name);
      if (!valid()) return null;
      final region = await crop(prepared.bytes);
      if (region == null) continue;
      if (!valid()) return null;
      final image = await media.importPreparedImage(prepared, crop: region);
      pages.add(imagePage(image));
    } else {
      final paper = await media.importDroppedPaper(file.bytes, file.name);
      pages.addAll(paper.pages);
      chapters.addAll(paper.chapters);
      if (paper.outlineWarning case final warning?) {
        warnings.add('${file.name}：$warning');
      }
    }
  }
  if (!valid() || pages.isEmpty) return null;
  return PaperImportResult(
    pages: pages,
    chapters: chapters,
    outlineWarning: warnings.isEmpty ? null : warnings.join('\n'),
  );
}
