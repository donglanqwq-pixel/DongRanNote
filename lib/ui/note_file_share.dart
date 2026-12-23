import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:share_plus/share_plus.dart';

Future<ShareResult?> shareNoteFile(
  BuildContext context, {
  required Uint8List bytes,
  required String filename,
  required String mimeType,
  SharePlus? shareClient,
}) async {
  if (!context.mounted) return null;
  final box = context.findRenderObject();
  if (box is! RenderBox || !box.attached || !box.hasSize) {
    throw StateError('无法确定分享窗口的位置，请重试。');
  }
  final buttonRect = MatrixUtils.transformRect(
    box.getTransformTo(null),
    Offset.zero & box.size,
  );
  if (!buttonRect.isFinite || buttonRect.isEmpty) {
    throw StateError('无法确定分享窗口的位置，请重试。');
  }
  final view = View.of(context);
  final viewport = Offset.zero & (view.physicalSize / view.devicePixelRatio);
  final origin = buttonRect.intersect(viewport);
  if (!origin.isFinite || origin.isEmpty) {
    throw StateError('无法确定分享窗口的位置，请重试。');
  }
  return (shareClient ?? SharePlus.instance).share(
    ShareParams(
      title: filename,
      files: [XFile.fromData(bytes, mimeType: mimeType, name: filename)],
      fileNameOverrides: [filename],
      sharePositionOrigin: origin,
    ),
  );
}
