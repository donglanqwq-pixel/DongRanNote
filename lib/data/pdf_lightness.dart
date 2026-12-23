import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import '../core/paper_appearance.dart';

/// Source image, straight RGBA, isolate input/output, immutable buffer and
/// decoded output can overlap. Reserve all six before reading any pixels.
const pdfLightnessWorkingCopies = 6;

/// PDF display/export only. The caller owns [source], including on failure.
/// Returns it unchanged when no reversal is needed; otherwise returns a new image.
Future<ui.Image> applyPdfLightness(
  ui.Image source,
  PdfLightness mode, {
  int maxWorkingBytes = 96 * 1024 * 1024,
}) async {
  if (mode == PdfLightness.original) return source;
  if (source.width * source.height * 4 * pdfLightnessWorkingCopies >
      maxWorkingBytes) {
    throw const FormatException('PDF 明度处理超过图像内存预算，请分批导出');
  }
  final raw = await source.toByteData(
    format: ui.ImageByteFormat.rawStraightRgba,
  );
  if (raw == null) throw StateError('无法读取 PDF 明度数据');
  final bytes = raw.buffer.asUint8List(raw.offsetInBytes, raw.lengthInBytes);
  final task = _PdfLightnessTask(bytes, mode);
  final transformed = kIsWeb
      ? await _map(task)
      : await compute(_map, task, debugLabel: 'notes.pdf.lightness');
  if (!transformed.inverted) return source;
  final buffer = await ui.ImmutableBuffer.fromUint8List(transformed.bytes);
  try {
    final descriptor = ui.ImageDescriptor.raw(
      buffer,
      width: source.width,
      height: source.height,
      pixelFormat: ui.PixelFormat.rgba8888,
    );
    try {
      final codec = await descriptor.instantiateCodec();
      try {
        return (await codec.getNextFrame()).image;
      } finally {
        codec.dispose();
      }
    } finally {
      descriptor.dispose();
    }
  } finally {
    buffer.dispose();
  }
}

class _PdfLightnessTask {
  const _PdfLightnessTask(this.bytes, this.mode);
  final Uint8List bytes;
  final PdfLightness mode;
}

class _PdfLightnessResult {
  const _PdfLightnessResult(this.bytes, this.inverted);
  final Uint8List bytes;
  final bool inverted;
}

Future<_PdfLightnessResult> _map(_PdfLightnessTask task) async {
  final bytes = task.bytes;
  var invert = task.mode == PdfLightness.inverted;
  if (!invert) {
    // Dominant substrate, not the colour of a single corner or text pixel.
    // Sample at most 1024 regularly spaced opaque pixels.
    final lightness = <int>[];
    final stride = math.max(1, ((bytes.length ~/ 4) / 1024).ceil());
    for (var pixel = 0; pixel < bytes.length ~/ 4; pixel += stride) {
      final at = pixel * 4;
      if (bytes[at + 3] < 128) continue;
      final r = bytes[at], g = bytes[at + 1], b = bytes[at + 2];
      lightness.add(math.max(r, math.max(g, b)) + math.min(r, math.min(g, b)));
    }
    lightness.sort();
    final dark = lightness.isNotEmpty && lightness[lightness.length ~/ 2] < 255;
    invert = (task.mode == PdfLightness.dark) != dark;
  }
  if (!invert) return _PdfLightnessResult(bytes, false);
  for (var at = 0; at < bytes.length; at += 4) {
    final r = bytes[at], g = bytes[at + 1], b = bytes[at + 2];
    // L ->1-L at constant H/S is this common offset, not255-channel.
    final offset =
        255 - math.max(r, math.max(g, b)) - math.min(r, math.min(g, b));
    // ImageDescriptor's rgba8888 input is premultiplied; preserve alpha while
    // converting the straight-alpha HSL result back to that representation.
    final alpha = bytes[at + 3] / 255;
    bytes[at] = ((r + offset) * alpha).round();
    bytes[at + 1] = ((g + offset) * alpha).round();
    bytes[at + 2] = ((b + offset) * alpha).round();
    if (kIsWeb && at > 0 && at % (256 * 1024) == 0) {
      await Future<void>.delayed(Duration.zero);
    }
  }
  return _PdfLightnessResult(bytes, true);
}
