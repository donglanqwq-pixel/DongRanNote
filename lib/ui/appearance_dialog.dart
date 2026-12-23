import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show SemanticsRole;

import 'package:flutter/foundation.dart' show kIsWeb, defaultTargetPlatform;

import 'package:material_ui/material_ui.dart';

import 'menu_motion.dart';

import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../data/library_repository.dart';
import 'app_theme.dart';
import 'note_color_controls.dart';
import 'note_dialog_route.dart';
import 'note_menu.dart' show NoteGlassSurface, noteDestructiveColorFor;

Future<void> showAppearanceDialog(
  BuildContext context,
  LibraryRepository repository,
) => showNoteDialog<void>(
  context: context,
  builder: (_) => AppearanceDialog(repository: repository),
);

class AppearanceDialog extends StatefulWidget {
  const AppearanceDialog({super.key, required this.repository});
  final LibraryRepository repository;
  @override
  State<AppearanceDialog> createState() => _AppearanceDialogState();
}

class _AppearanceDialogState extends State<AppearanceDialog> {
  static const presets = {
    '暮石': '#59545E',
    '石墨': '#45454D',
    '银灰': '#89848C',
    '雾蓝': '#64748B',
    '冬日雾蓝': '#315CAA',
    '海蓝': '#2867CC',
    '深海': '#244775',
    '晴空': '#418DC1',
    '靛青': '#454BB1',
    '鸢尾': '#6253BF',
    '薄暮紫': '#7957A6',
    '藤紫': '#9A75BE',
    '葡萄': '#773D8C',
    '梅子': '#98477F',
    '莓红': '#B83C76',
    '暖玫瑰': '#AE4058',
    '珊瑚': '#D3686B',
    '朱砂': '#C4473B',
    '陶土': '#B6624A',
    '赭石': '#A65A32',
    '炉边铜': '#96613B',
    '琥珀': '#BA8134',
    '沙金': '#B19B67',
    '可可': '#775B55',
  };
  late HSLColor selected;
  late int initialColor;
  String? pending;
  String? error;
  Completer<void>? writing;
  bool closing = false;
  bool allowPop = false;
  bool adjusting = false;

  @override
  void initState() {
    super.initState();
    initialColor = parseThemeSeed(widget.repository.settings['themeColor'])
        .toARGB32();
    selected = HSLColor.fromColor(Color(initialColor));
  }

  String hex(Color color) =>
      '#${(color.toARGB32() & 0xffffff).toRadixString(16).padLeft(6, '0').toUpperCase()}';

  void choose(HSLColor value) {
    if (closing) return;
    setState(() {
      selected = value;
      if (isForbiddenThemeGreen(value.toColor())) {
        error = '主题色不允许使用绿色';
        return;
      }
      error = null;
    });
    if (!adjusting) commitSelection();
  }

  void commitSelection() {
    if (isForbiddenThemeGreen(selected.toColor())) return;
    final value = hex(selected.toColor());
    if (pending == null &&
        value ==
            hex(parseThemeSeed(widget.repository.settings['themeColor']))) {
      return;
    }
    pending = value;
    unawaited(flush());
  }

  void endAdjustment() {
    adjusting = false;
    commitSelection();
  }

  // Only one settings commit runs at a time. While it awaits storage, replace
  // the pending value with the latest input rather than enqueueing every frame.
  Future<bool> flush() async {
    if (writing != null) {
      await writing!.future;
      return pending == null;
    }
    final completion = Completer<void>();
    writing = completion;
    while (pending != null) {
      final value = pending!;
      try {
        await widget.repository.saveSettings({'themeColor': value});
        if (pending == value) pending = null;
      } catch (_) {
        if (mounted) setState(() => error = '保存失败，请重试');
        break;
      }
    }
    writing = null;
    completion.complete();
    if (mounted) setState(() {});
    return pending == null;
  }

  Future<void> close() async {
    if (closing) return;
    if (adjusting) endAdjustment();
    setState(() => closing = true);
    final success = await flush();
    if (!mounted) return;
    if (!success) {
      setState(() => closing = false);
      return;
    }
    setState(() => allowPop = true);
    await WidgetsBinding.instance.endOfFrame;
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: allowPop,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) unawaited(close());
    },
    child: Dialog(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      semanticsRole: kIsWeb || defaultTargetPlatform != TargetPlatform.iOS
          ? SemanticsRole.none
          : SemanticsRole.dialog,
      child: Semantics(
        role: kIsWeb || defaultTargetPlatform != TargetPlatform.iOS
            ? SemanticsRole.dialog
            : null,
        scopesRoute: true,
        namesRoute: kIsWeb || defaultTargetPlatform != TargetPlatform.iOS,
        explicitChildNodes: true,
        label: kIsWeb || defaultTargetPlatform != TargetPlatform.iOS
            ? '主题配色'
            : null,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: NoteGlassSurface(
            radius: 26,
            child: Builder(
              builder: (context) {
                final foreground = NoteGlassSurface.foregroundOf(context);
                final selectedColor = selected.toColor();
                return SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: ExcludeSemantics(
                              excluding:
                                  kIsWeb ||
                                  defaultTargetPlatform != TargetPlatform.iOS,
                              child: Text(
                                '主题配色',
                                style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w600,
                                  color: foreground,
                                ),
                              ),
                            ),
                          ),
                          IconButton(
                            tooltip: '恢复默认',
                            onPressed: closing
                                ? null
                                : () => choose(
                                    HSLColor.fromColor(defaultThemeSeed),
                                  ),
                            icon: const Icon(LucideIcons.rotateCcw, size: 19),
                          ),
                          IconButton(
                            tooltip: '关闭主题配色',
                            onPressed: close,
                            icon: const Icon(LucideIcons.x, size: 19),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      LayoutBuilder(
                        builder: (context, constraints) {
                          final fits = (constraints.maxWidth / 44).floor();
                          final columns = fits >= 6
                              ? 6
                              : math.max(1, math.min(4, fits));
                          return IgnorePointer(
                            ignoring: closing,
                            child: NoteColorControls(
                              initialColor: initialColor,
                              color: selectedColor.toARGB32(),
                              keyPrefix: 'theme',
                              columns: columns,
                              paletteValues: [
                                for (final hex in presets.values)
                                  parseThemeSeed(hex).toARGB32(),
                              ],
                              paletteNames: presets.keys.toList(),
                              paletteCellKey: (i) => ValueKey(
                                'theme-preset-${presets.keys.elementAt(i)}',
                              ),
                              hueKey: const ValueKey('theme-H'),
                              saturationKey: const ValueKey('theme-S'),
                              lightnessKey: const ValueKey('theme-L'),
                              onChanged: (value) =>
                                  choose(HSLColor.fromColor(Color(value))),
                              onChangeStart: () => adjusting = true,
                              onChangeEnd: endAdjustment,
                            ),
                          );
                        },
                      ),
                      NotePresence(
                        visible: error != null,
                        axis: Axis.vertical,
                        alignment: Alignment.topLeft,
                        child: Padding(
                          padding: const EdgeInsets.only(top: 10),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  error ?? '',
                                  style: TextStyle(
                                    color: noteDestructiveColorFor(context),
                                  ),
                                ),
                              ),
                              NotePresence(
                                visible: pending != null,
                                axis: Axis.horizontal,
                                child: IconButton(
                                  tooltip: '重试保存主题',
                                  onPressed: () {
                                    setState(() => error = null);
                                    unawaited(flush());
                                  },
                                  icon: const Icon(
                                    LucideIcons.refreshCw,
                                    size: 20,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    ),
  );
}
