import 'export_service.dart';
import '../core/models.dart';

/// Reusable export choices only. File names and page numbers belong to a note
/// and are deliberately never persisted here.
class ExportPreferences {
  const ExportPreferences({
    this.options = const ExportOptions(),
    this.range = 'all',
  });

  static const settingsKey = 'exportPreferences';
  final ExportOptions options;
  final String range;

  factory ExportPreferences.fromJson(Object? value) {
    final json = value is Map ? value : const <String, Object?>{};
    double number(String key, double fallback, double min, double max) {
      final value = json[key];
      return value is num && value.isFinite && value >= min && value <= max
          ? value.toDouble()
          : fallback;
    }

    bool flag(String key, bool fallback) =>
        json[key] is bool ? json[key] as bool : fallback;
    final scale = number('scale', 2, 1, 4);
    final quality = number('quality', 90, 40, 100);
    return ExportPreferences(
      range: const ['all', 'current', 'range'].contains(json['range'])
          ? json['range'] as String
          : 'all',
      options: ExportOptions(
        format: ExportFormat.values.firstWhere(
          (format) => format.name == json['format'],
          orElse: () => ExportFormat.pdf,
        ),
        scale: const [1.0, 2.0, 3.0, 4.0].contains(scale) ? scale : 2,
        quality: quality == quality.roundToDouble() ? quality.toInt() : 90,
        includeBackground: flag('background', true),
        watermark: flag('watermark', false),
        watermarkText: json['watermarkText'] is String
            ? json['watermarkText'] as String
            : '冬冉Note',
        watermarkOpacity: number('opacity', .35, .1, 1),
        watermarkSize: number('size', 12, 8, 40),
        watermarkMargin: number('margin', 18, 4, 60),
        paperTheme: PaperTheme.values.firstWhere(
          (theme) => theme.name == json['paperTheme'],
          orElse: () => PaperTheme.original,
        ),
        adaptInkLightness: flag('adaptInkLightness', true),
        adjustPdfBackground: flag('adjustPdfBackground', false),
      ),
    );
  }

  Map<String, dynamic> toJson() => {
    'format': options.format.name,
    'range': range,
    'scale': options.scale,
    'quality': options.quality,
    'background': options.includeBackground,
    'watermark': options.watermark,
    'watermarkText': options.watermarkText,
    'opacity': options.watermarkOpacity,
    'size': options.watermarkSize,
    'margin': options.watermarkMargin,
    'paperTheme': options.paperTheme.name,
    'adaptInkLightness': options.adaptInkLightness,
    'adjustPdfBackground': options.adjustPdfBackground,
  };
}
