import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../core/models.dart';
import '../data/export_preferences.dart';
import '../data/export_service.dart';
import '../data/library_repository.dart';
import '../data/media_service.dart';
import 'common.dart';
import 'editor_dialogs.dart';
import 'file_delivery_actions.dart';

/// The library supplies a saved snapshot. The canvas can still receive ink
/// behind its non-modal panel, so settle that input just before rendering.
Future<void> showNotebookExport(
  BuildContext context, {
  required LibraryRepository repo,
  required MediaService media,
  required Notebook notebook,
  int? currentPage,
  Future<Notebook?> Function()? settleInput,
  Rect? anchor,
  Rect? toolbar,
  Axis axis = Axis.horizontal,
}) async {
  final epoch = repo.restoreEpoch;
  await showExportDialog(
    context,
    notebook,
    currentPage,
    anchor: anchor,
    axis: axis,
    toolbar: toolbar,
    preferences: ExportPreferences.fromJson(
      repo.settings[ExportPreferences.settingsKey],
    ),
    preview: (page, options) async {
      final cache = MediaService(repo, pixelBudget: 12 * 1024 * 1024);
      cache.pinPages([page], pixels: 800);
      try {
        return await ExportService(cache).renderImage(
          page,
          ExportOptions(
            format: options.format == ExportFormat.jpg
                ? ExportFormat.jpg
                : ExportFormat.png,
            scale: math.min(
              options.scale,
              800 / math.max(page.width, page.height),
            ),
            quality: options.quality,
            includeBackground: options.includeBackground,
            watermark: options.watermark,
            watermarkText: options.watermarkText,
            watermarkSize: options.watermarkSize,
            watermarkMargin: options.watermarkMargin,
            watermarkOpacity: options.watermarkOpacity,
            paperTheme: options.paperTheme,
            adaptInkLightness: options.adaptInkLightness,
            adjustPdfBackground: options.adjustPdfBackground,
          ),
        );
      } finally {
        cache.dispose();
      }
    },
    prepare: (request) async {
      final note = settleInput == null ? notebook : await settleInput();
      if (!context.mounted || repo.restoreEpoch != epoch) return null;
      if (note == null) return null;
      final result = await ExportService(media).export(note, request.options);
      if (!context.mounted || repo.restoreEpoch != epoch) return null;
      final warnings = [...result.warnings];
      try {
        await repo.saveSettings({
          ExportPreferences.settingsKey: request.preferences.toJson(),
        });
      } catch (_) {
        warnings.add('导出选项未记住');
      }
      if (!context.mounted || repo.restoreEpoch != epoch) return null;
      if (warnings.isNotEmpty) {
        showNotice(context, warnings.join('；'));
      }
      return PreparedNoteFile(
        bytes: result.bytes,
        filename: '${request.filename}.${result.extension}',
        mimeType: result.mimeType,
      );
    },
  );
}
