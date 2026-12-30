import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:image/image.dart' as img;

/// Capture at the caller's chosen frame inside WidgetTester.runAsync.
/// Direct RGBA and decoded PNG differ at translucent pixels; keep the source
/// used by each comparison rather than silently changing its reference.
Future<void> saveTestFrame(
  GlobalKey key,
  String path, {
  double pixelRatio = 1,
  int? jpegQuality,
  bool rawRgba = false,
}) async {
  final boundary =
      key.currentContext!.findRenderObject() as RenderRepaintBoundary;
  final frame = await boundary.toImage(pixelRatio: pixelRatio);
  final width = frame.width;
  final height = frame.height;
  final ui.ImageByteFormat format = rawRgba
      ? ui.ImageByteFormat.rawRgba
      : ui.ImageByteFormat.png;
  final ByteData bytes;
  try {
    bytes = (await frame.toByteData(format: format))!;
  } finally {
    frame.dispose();
  }

  final file = File(path);
  await file.parent.create(recursive: true);
  final data = Uint8List.sublistView(bytes);
  if (jpegQuality == null) {
    await file.writeAsBytes(data);
    return;
  }
  final raster = rawRgba
      ? img.Image.fromBytes(
          width: width,
          height: height,
          bytes: bytes.buffer,
          bytesOffset: bytes.offsetInBytes,
          numChannels: 4,
          order: img.ChannelOrder.rgba,
        )
      : img.decodePng(data)!;
  await file.writeAsBytes(img.encodeJpg(raster, quality: jpegQuality));
}
