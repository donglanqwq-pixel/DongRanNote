import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class SystemOcrCapabilities {
  const SystemOcrCapabilities({
    required this.languages,
    required this.maxImageDimension,
  });
  static const unavailable = SystemOcrCapabilities(
    languages: [],
    maxImageDimension: 0,
  );
  final List<String> languages;
  final int maxImageDimension;
  bool get available => languages.isNotEmpty && maxImageDimension > 0;
}

class SystemOcrWord {
  const SystemOcrWord(this.text, this.bounds);
  final String text;
  final Rect bounds;
}

class SystemOcrLine {
  const SystemOcrLine(this.text, this.words);
  final String text;
  final List<SystemOcrWord> words;
}

/// System-recognized text in decoded image pixels, before paper transforms.
/// These are derived results; they never replace the source image or ink.
class SystemOcrResult {
  const SystemOcrResult({
    required this.size,
    required this.language,
    required this.lines,
  });
  final Size size;
  final String language;
  final List<SystemOcrLine> lines;
  String get text => lines.map((line) => line.text).join('\n');

  factory SystemOcrResult.fromMap(Map<dynamic, dynamic> value) {
    final width = value['width'], height = value['height'];
    if (width is! num ||
        height is! num ||
        !width.isFinite ||
        !height.isFinite ||
        width <= 0 ||
        height <= 0 ||
        value['language'] is! String ||
        value['lines'] is! List) {
      throw const FormatException('系统识别结果格式无效');
    }
    final size = Size(width.toDouble(), height.toDouble());
    final lines = <SystemOcrLine>[];
    for (final line in value['lines'] as List) {
      if (line is! Map || line['text'] is! String || line['words'] is! List) {
        throw const FormatException('系统识别行格式无效');
      }
      final words = <SystemOcrWord>[];
      for (final word in line['words'] as List) {
        if (word is! Map ||
            word['text'] is! String ||
            word['bounds'] is! List) {
          throw const FormatException('系统识别坐标无效');
        }
        final bounds = word['bounds'] as List;
        if (bounds.length != 4 ||
            bounds.any((v) => v is! num || !v.isFinite) ||
            (bounds[2] as num) < 0 ||
            (bounds[3] as num) < 0) {
          throw const FormatException('系统识别坐标无效');
        }
        final rect = Rect.fromLTWH(
          (bounds[0] as num).toDouble(),
          (bounds[1] as num).toDouble(),
          (bounds[2] as num).toDouble(),
          (bounds[3] as num).toDouble(),
        ).intersect(Offset.zero & size);
        if (!rect.isEmpty) {
          words.add(SystemOcrWord(word['text'] as String, rect));
        }
      }
      lines.add(
        SystemOcrLine(line['text'] as String, List.unmodifiable(words)),
      );
    }
    return SystemOcrResult(
      size: size,
      language: value['language'] as String,
      lines: List.unmodifiable(lines),
    );
  }
}

/// Thin platform bridge. Recognition engines and models belong to the OS.
/// Calls are serialized across instances on the same Dart executor.
class SystemOcr {
  SystemOcr({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('lightweight_notes/ocr');
  final MethodChannel _channel;
  static Future<void>? _pending;

  Future<T> _serial<T>(Future<T> Function() action) {
    final previous = _pending;
    final released = Completer<void>();
    _pending = released.future;
    return () async {
      if (previous != null) await previous;
      try {
        return await action();
      } finally {
        // No completed tail is retained across an idle executor/lifecycle.
        if (identical(_pending, released.future)) _pending = null;
        released.complete();
      }
    }();
  }

  Future<SystemOcrCapabilities> capabilities() => _serial(() async {
    if (kIsWeb) return SystemOcrCapabilities.unavailable;
    try {
      final value = await _channel.invokeMapMethod<String, dynamic>(
        'capabilities',
      );
      if (value == null || value['available'] != true) {
        return SystemOcrCapabilities.unavailable;
      }
      final languages = value['languages'], limit = value['maxImageDimension'];
      if (languages is! List ||
          languages.any((v) => v is! String) ||
          limit is! int ||
          limit <= 0) {
        throw const FormatException('系统识别能力格式无效');
      }
      return SystemOcrCapabilities(
        languages: List<String>.unmodifiable(languages.cast<String>()),
        maxImageDimension: limit,
      );
    } on MissingPluginException {
      return SystemOcrCapabilities.unavailable;
    }
  });

  Future<SystemOcrResult?> recognize(Uint8List bytes, {String? language}) =>
      _serial(() async {
        if (kIsWeb) return null;
        if (bytes.isEmpty || bytes.length > 16 * 1024 * 1024) {
          throw const FormatException('识别图像为空或超过16 MiB');
        }
        try {
          final value = await _channel.invokeMapMethod<dynamic, dynamic>(
            'recognize',
            {'bytes': bytes, 'language': ?language},
          );
          return value == null ? null : SystemOcrResult.fromMap(value);
        } on MissingPluginException {
          return null;
        }
      });
}
