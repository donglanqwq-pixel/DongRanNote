import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../data/library_repository.dart';
import '../platform/pencil_bridge.dart';
import 'appearance_dialog.dart';
import 'library_background.dart';
import 'settings_base.dart' as base;

export 'settings_base.dart' show settingsContentMaxWidth, toolLabels, toolIcons;

/// Adds the appearance action to the existing settings app bar while preserving
/// the existing backup/input settings implementation and state lifecycle.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    required this.repository,
    this.capabilities = const PencilCapabilities(),
    this.closeOnReplace = false,
    this.editorVisibility,
    this.onClose,
    this.onBusyChanged,
    this.onBrushResponseChanged,
    this.beforeLibraryOperation,
    this.fromLibrary = false,
  });
  final LibraryRepository repository;
  final PencilCapabilities capabilities;
  final bool closeOnReplace;
  final ValueListenable<bool>? editorVisibility;
  final VoidCallback? onClose;
  final ValueChanged<bool>? onBusyChanged;
  final ValueChanged<Map<String, dynamic>>? onBrushResponseChanged;
  final Future<void> Function()? beforeLibraryOperation;
  final bool fromLibrary;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    if (!widget.fromLibrary) {
      // Drawer blur changes every frame; its static controls do not.
      return RepaintBoundary(
        key: const ValueKey('settings-foreground'),
        child: _content(context),
      );
    }
    // Keep the complete opaque page together below the route's fade/slide.
    // This includes the wallpaper and its tone mapping, not just the list.
    return RepaintBoundary(
      key: const ValueKey('library-settings-route'),
      child: LibraryBackground(
        repository: widget.repository,
        blurWallpaper: true,
        child: LibraryGlassSurface(
          key: const ValueKey('library-settings-surface'),
          child: RepaintBoundary(
            key: const ValueKey('settings-foreground'),
            child: _settings(headerAction: _appearanceButton(context)),
          ),
        ),
      ),
    );
  }

  Widget _content(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      _settings(),
      Positioned(
        top: 0,
        right: 8,
        child: SafeArea(
          bottom: false,
          child: SizedBox(
            height: kToolbarHeight,
            width: 48,
            child: Material(
              type: MaterialType.transparency,
              child: _appearanceButton(context),
            ),
          ),
        ),
      ),
    ],
  );

  Widget _settings({Widget? headerAction}) => base.SettingsScreen(
    repository: widget.repository,
    capabilities: widget.capabilities,
    closeOnReplace: widget.closeOnReplace,
    editorVisibility: widget.editorVisibility,
    onClose: widget.onClose,
    onBrushResponseChanged: widget.onBrushResponseChanged,
    beforeLibraryOperation: widget.beforeLibraryOperation,
    fromLibrary: widget.fromLibrary,
    headerAction: headerAction,
    onBusyChanged: (value) {
      if (mounted && _busy != value) setState(() => _busy = value);
      widget.onBusyChanged?.call(value);
    },
  );

  Widget _appearanceButton(BuildContext context) => IconButton(
    tooltip: '主题色',
    icon: const Icon(LucideIcons.palette),
    onPressed: _busy
        ? null
        : () => showAppearanceDialog(context, widget.repository),
  );
}
