import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';

import 'menu_motion.dart';

import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../core/interaction.dart';
import '../core/models.dart';
import '../core/adaptive_eraser.dart';
import '../core/scribble.dart';
import '../core/feature_defaults.dart';
import '../core/editor_controller.dart';
import '../data/library_repository.dart';
import '../platform/pencil_bridge.dart';
import '../platform/note_sync_controller.dart';
import '../platform/note_storage.dart';
import 'note_storage_dialog.dart';
import 'note_sync_panel.dart';
import 'note_windows.dart';
import '../platform/close_guard.dart';
import 'common.dart';
import 'brush_presets_dialog.dart';
import 'gesture_audit_dialog.dart';
import 'erase_dataset_dialog.dart';
import 'note_dialog.dart';
import 'file_delivery_actions.dart';
import 'note_dialog_route.dart';
import 'note_busy_overlay.dart';
import 'preference_group.dart';
import 'setting_choice.dart';
import 'paper_style_controls.dart';
import 'utility_section.dart';
import 'library_background.dart';
import 'note_menu.dart'
    show noteDestructiveButtonStyleFor, noteDestructiveColorFor;

const settingsContentMaxWidth = 520.0;

String _multiplierLabel(double v) =>
    '${v.toStringAsFixed(v == v.round() ? 0 : 1)}×';

const toolLabels = <InputTool, String>{
  InputTool.pen: '书写笔',
  InputTool.eraser: '橡皮擦',
  InputTool.lasso: '圈选',
  InputTool.move: '移动',
  InputTool.magnifier: '放大镜',
  InputTool.disabled: '禁用单指',
};
const toolIcons = <InputTool, IconData>{
  InputTool.pen: LucideIcons.penLine,
  InputTool.eraser: LucideIcons.eraser,
  InputTool.lasso: LucideIcons.lassoSelect,
  InputTool.move: LucideIcons.move,
  InputTool.magnifier: LucideIcons.zoomIn,
  InputTool.disabled: LucideIcons.pointerOff,
};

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
    this.headerAction,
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
  final Widget? headerAction;
  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  bool _paperExpanded = false;
  bool busy = false, _waitingRestoreChoice = false;
  final _pendingBrushResponse = <String, dynamic>{};
  Timer? _brushResponseTimer;
  Completer<void>? _brushResponseWriting;
  bool _brushResponseFailed = false, _closing = false;
  bool get _hasPendingBrushResponse =>
      _pendingBrushResponse.isNotEmpty || _brushResponseWriting != null;
  late final void Function() _removeCloseGuard;
  late PencilCapabilities capabilities = widget.capabilities;
  LibraryRepository? _listeningRepository;
  late Map<String, dynamic> _observedSettings;
  late bool _observedRecoveryBackup;
  LibraryRepository get repo => widget.repository;
  Map<String, dynamic> get settings => repo.settings;
  @override
  void initState() {
    super.initState();
    _observedSettings = settings;
    _observedRecoveryBackup = repo.hasRecoveryBackup;
    _removeCloseGuard = appCloseGuards.add(() async {
      if (busy) throw StateError('正在备份或恢复，请等待完成后再关闭。');
      if (!await _flushBrushResponse()) throw StateError('笔触设置未保存，请重试。');
    }, hasPendingChanges: () => busy || _hasPendingBrushResponse);
    widget.editorVisibility?.addListener(_onVisibilityChanged);
    _onVisibilityChanged();
  }

  @override
  void didUpdateWidget(SettingsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.editorVisibility != oldWidget.editorVisibility) {
      oldWidget.editorVisibility?.removeListener(_onVisibilityChanged);
      widget.editorVisibility?.addListener(_onVisibilityChanged);
    }
    if (widget.editorVisibility != oldWidget.editorVisibility ||
        widget.repository != oldWidget.repository) {
      _onVisibilityChanged();
    }
  }

  bool get _active => widget.editorVisibility?.value ?? true;

  void _onVisibilityChanged() {
    final repository = _active ? repo : null;
    if (_listeningRepository != repository) {
      _listeningRepository?.removeListener(_onRepositoryChanged);
      _listeningRepository = repository;
      repository?.addListener(_onRepositoryChanged);
    }
    if (_active) {
      _onRepositoryChanged();
      unawaited(_refreshCapabilities());
    }
  }

  void _onRepositoryChanged() {
    // A note save also notifies this repository, twice. Neither notification
    // changes any setting or requires rebuilding a visible drawer.
    if (identical(_observedSettings, settings) &&
        _observedRecoveryBackup == repo.hasRecoveryBackup) {
      return;
    }
    _observedSettings = settings;
    _observedRecoveryBackup = repo.hasRecoveryBackup;
    setState(() {});
  }

  Future<void> _refreshCapabilities() async {
    final value = await PencilBridge.queryCapabilities();
    if (!mounted || !_active) return;
    if (value.doubleTap != capabilities.doubleTap) {
      setState(() => capabilities = value);
    }
  }

  @override
  void dispose() {
    widget.editorVisibility?.removeListener(_onVisibilityChanged);
    _listeningRepository?.removeListener(_onRepositoryChanged);
    _brushResponseTimer?.cancel();
    _removeCloseGuard();
    super.dispose();
  }

  Future<void> set(String key, Object value) => repo.saveSettings({
    key: value,
    if (key == 'toolbarDock') 'toolbarX': null,
    if (key == 'toolbarDock') 'toolbarY': null,
  });
  void _setBusy(bool value) {
    setState(() {
      busy = value;
      if (!value) _waitingRestoreChoice = false;
    });
    _notifyPending();
  }

  void _notifyPending() =>
      widget.onBusyChanged?.call(busy || _hasPendingBrushResponse);

  void _changeBrushResponse(String key, bool value) {
    setState(() {
      _pendingBrushResponse[key] = value;
      _brushResponseFailed = false;
    });
    _notifyPending();
    widget.onBrushResponseChanged?.call(Map.of(_pendingBrushResponse));
    _brushResponseTimer?.cancel();
    _brushResponseTimer = Timer(const Duration(milliseconds: 180), () {
      _brushResponseTimer = null;
      unawaited(_flushBrushResponse());
    });
  }

  Future<bool> _flushBrushResponse() async {
    if (!_hasPendingBrushResponse) return true;
    _brushResponseTimer?.cancel();
    _brushResponseTimer = null;
    if (_brushResponseWriting != null) {
      await _brushResponseWriting!.future;
      return _pendingBrushResponse.isEmpty;
    }
    final completion = Completer<void>();
    _brushResponseWriting = completion;
    while (_pendingBrushResponse.isNotEmpty) {
      final patch = Map<String, dynamic>.of(_pendingBrushResponse);
      try {
        await set('currentBrush', {
          ...Map<String, dynamic>.from(
            settings['currentBrush'] as Map? ?? const {},
          ),
          ...patch,
        });
        for (final entry in patch.entries) {
          if (_pendingBrushResponse[entry.key] == entry.value) {
            _pendingBrushResponse.remove(entry.key);
          }
        }
        _brushResponseFailed = false;
      } catch (_) {
        _brushResponseFailed = true;
        break;
      }
    }
    _brushResponseWriting = null;
    completion.complete();
    if (mounted) {
      setState(() {});
      _notifyPending();
    }
    return _pendingBrushResponse.isEmpty;
  }

  Future<void> _close() async {
    if (busy || _closing) return;
    _closing = true;
    final saved = await _flushBrushResponse();
    _closing = false;
    if (!mounted || !saved) return;
    if (widget.onClose != null) {
      widget.onClose!();
    } else {
      Navigator.pop(context);
    }
  }

  Future<void> backup() async {
    await showFileDeliveryDialog(
      context,
      title: '导出完整备份',
      prepare: (_) async {
        _setBusy(true);
        try {
          if (widget.beforeLibraryOperation case final prepare?) {
            await prepare();
          }
          if (!mounted) return null;
          final bytes = await NoteWindows.withOtherEditors(
            context,
            repo,
            repo.exportBackup,
          );
          if (!mounted) return null;
          final stamp = DateTime.now().toIso8601String().substring(0, 10);
          return PreparedNoteFile(
            filename: '冬冉Note-完整备份-$stamp.dlbackup',
            bytes: bytes,
            mimeType: 'application/octet-stream',
          );
        } finally {
          if (mounted) _setBusy(false);
        }
      },
    );
  }

  Future<void> restore() async {
    if (!await _flushBrushResponse() || !mounted) return;
    final picked = await guarded(
      context,
      () => FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['dlbackup'],
        withData: true,
        allowMultiple: true,
      ),
    );
    if (picked == null || !mounted) return;
    _setBusy(true);
    var closeAfterRestore = false;
    try {
      if (widget.beforeLibraryOperation case final prepare?) {
        await prepare();
      }
      if (!mounted) return;
      if (picked.files.isEmpty) return;
      final files = <PreparedBackup>[];
      var noteCount = 0, pageCount = 0, folderCount = 0, assetCount = 0;
      for (final file in picked.files) {
        final bytes = file.bytes;
        if (bytes == null) throw const FormatException('无法读取所选文件');
        final prepared = await repo.prepareBackup(bytes);
        final summary = prepared.summary;
        files.add(prepared);
        noteCount += summary.noteCount;
        pageCount += summary.pageCount;
        folderCount += summary.folderCount;
        assetCount += summary.assetCount;
      }
      bool replace = false;
      if (!mounted) return;
      setState(() => _waitingRestoreChoice = true);
      final proceed = await showNoteDialog<bool>(
        context: context,
        builder: (context) => StatefulBuilder(
          builder: (context, update) => NoteDialog(
            width: 460,
            title: '备份校验通过',
            content: SizedBox(
              width: 420,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '$noteCount 份内容，$pageCount 页，$folderCount 个文件夹，$assetCount 个资源。',
                  ),
                  const SizedBox(height: 16),
                  RadioGroup<bool>(
                    groupValue: replace,
                    onChanged: (v) => update(() => replace = v ?? false),
                    child: Column(
                      children: [
                        const RadioListTile<bool>(
                          value: false,
                          title: Text('合并恢复'),
                          subtitle: Text('保留当前内容，导入为独立副本'),
                        ),
                        const RadioListTile<bool>(
                          value: true,
                          title: Text('替换当前笔记库'),
                          subtitle: Text('当前数据会被备份内容替换；保留一次可恢复副本'),
                        ),
                      ],
                    ),
                  ),
                  NotePresence(
                    visible: replace,
                    axis: Axis.vertical,
                    alignment: Alignment.topLeft,
                    child: Text(
                      '替换将影响当前全部笔记、文件夹、预设和设置。',
                      style: TextStyle(color: noteDestructiveColorFor(context)),
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('开始恢复'),
              ),
            ],
          ),
        ),
      );
      if (mounted) setState(() => _waitingRestoreChoice = false);
      if (proceed == true) {
        if (!mounted) return;
        await NoteWindows.withOtherEditors(
          context,
          repo,
          () => repo.restorePreparedBackups(files, replace: replace),
        );
        if (replace) EditorController.sharedClipboard.clear();
        if (mounted) {
          showNotice(context, '笔记已从备份恢复。');
          closeAfterRestore = replace && widget.closeOnReplace;
        }
      }
    } catch (e) {
      if (mounted) showNotice(context, '恢复未执行：$e');
    } finally {
      if (mounted) _setBusy(false);
    }
    if (closeAfterRestore && mounted) await _close();
  }

  Widget section(
    String title,
    List<Widget> Function() buildChildren,
  ) => Builder(
    // Keep the existing ListView's lazy mounting boundary around each group.
    builder: (_) => Padding(
      padding: const EdgeInsets.only(bottom: 22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          PreferenceHeading(title),
          Semantics(
            container: true,
            child: PreferenceGroup(children: buildChildren()),
          ),
        ],
      ),
    ),
  );

  Widget toggle(String title, String key, bool fallback, {String? subtitle}) =>
      SwitchListTile(
        title: Text(title),
        subtitle: subtitle == null ? null : Text(subtitle),
        value: settings[key] as bool? ?? fallback,
        onChanged: (v) => guarded(context, () => set(key, v)),
      );
  Widget choice(
    String title,
    String key,
    String fallback,
    Map<String, String> values,
  ) {
    final value = values.containsKey(settings[key])
        ? settings[key] as String
        : fallback;
    return SettingChoice<String>(
      label: title,
      valueLabel: values[value]!,
      currentValue: value,
      itemBuilder: (_) => [
        for (final e in values.entries)
          PopupMenuItem(value: e.key, child: Text(e.value)),
      ],
      onSelected: (v) => guarded(context, () => set(key, v)),
    );
  }

  Map<String, dynamic> _brushResponseValues() {
    final current = Map<String, dynamic>.from(
      settings['currentBrush'] as Map? ?? const {},
    );
    current.addAll(_pendingBrushResponse);
    return BrushPreset.fromJson(current).toJson();
  }

  Widget brushToggle(String title, String key, Map<String, dynamic> values) =>
      SwitchListTile(
        title: Text(title),
        value: values[key] == true,
        onChanged: (value) => _changeBrushResponse(key, value),
      );

  EdgeInsets _listPadding(BuildContext context) {
    if (!widget.fromLibrary) {
      return EdgeInsets.all(widget.onClose == null ? 24 : 8);
    }
    final inset = MediaQuery.paddingOf(context);
    final horizontal = MediaQuery.sizeOf(context).width < 600 ? 12.0 : 24.0;
    return EdgeInsets.fromLTRB(
      horizontal + inset.left,
      8,
      horizontal + inset.right,
      24 + inset.bottom,
    );
  }

  Widget _withBackGuard(Widget child) {
    Widget guard(bool active, Widget child) => PopScope(
      canPop: !active || (!busy && !_hasPendingBrushResponse),
      onPopInvokedWithResult: (didPop, _) {
        if (active && !didPop) unawaited(_close());
      },
      child: child,
    );
    final visibility = widget.editorVisibility;
    if (visibility == null) {
      return guard(
        true,
        Shortcuts(
          shortcuts: const {
            SingleActivator(LogicalKeyboardKey.escape): DismissIntent(),
          },
          child: Actions(
            actions: {
              DismissIntent: CallbackAction<DismissIntent>(
                onInvoke: (_) {
                  if (ModalRoute.of(context)?.isCurrent ?? false) {
                    unawaited(_close());
                  }
                  return null;
                },
              ),
            },
            child: Focus(autofocus: true, child: child),
          ),
        ),
      );
    }
    return ValueListenableBuilder(
      valueListenable: visibility,
      child: child,
      builder: (context, active, child) => guard(active, child!),
    );
  }

  @override
  Widget build(BuildContext context) => _withBackGuard(
    Scaffold(
      backgroundColor: widget.onClose == null && !widget.fromLibrary
          ? null
          : Colors.transparent,
      appBar: AppBar(
        backgroundColor: widget.onClose == null && !widget.fromLibrary
            ? null
            : Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        title: const Text('设置与备份'),
        actions: widget.headerAction == null
            ? null
            : [widget.headerAction!, const SizedBox(width: 8)],
        leading: IconButton(
          tooltip: widget.onClose == null ? '返回' : '关闭设置',
          icon: Icon(
            widget.onClose == null ? LucideIcons.arrowLeft : LucideIcons.x,
          ),
          onPressed: busy ? null : _close,
        ),
      ),
      body: Stack(
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              final sideSpace = constraints.maxWidth > settingsContentMaxWidth
                  ? (constraints.maxWidth - settingsContentMaxWidth) / 2
                  : 0.0;
              late final brushValues = _brushResponseValues();
              return ListView(
                scrollCacheExtent: const ScrollCacheExtent.pixels(0),
                padding:
                    _listPadding(context) +
                    EdgeInsets.symmetric(horizontal: sideSpace),
                children: [
                  section(
                    '输入与手势',
                    () => [
                      toggle(
                        '双指轻点撤销',
                        'twoFingerUndo',
                        true,
                        subtitle: '拖动、捏合和旋转不会触发轻点操作',
                      ),
                      toggle('三指轻点重做', 'threeFingerRedo', true),
                      SwitchListTile(
                        title: const Text('Pencil 双敲临时橡皮'),
                        value: settings['pencilDoubleTap'] as bool? ?? true,
                        subtitle: Text(
                          capabilities.doubleTap
                              ? '擦完一笔，自动回到原工具'
                              : capabilities.reason ==
                                    'system_preference_is_not_eraser'
                              ? '在系统设置将双敲设为“切换橡皮擦”'
                              : '当前无法使用 Pencil 双敲',
                        ),
                        onChanged: capabilities.doubleTap
                            ? (v) => guarded(
                                context,
                                () => set('pencilDoubleTap', v),
                              )
                            : null,
                      ),
                      toggle(
                        '涂擦放大',
                        'adaptiveEraser',
                        featureDefaults['adaptiveEraser']!,
                        subtitle: '实验功能：手指或Pencil快速往返时临时扩大橡皮',
                      ),
                      NotePresence(
                        visible: featureEnabled(settings, 'adaptiveEraser'),
                        axis: Axis.vertical,
                        child: SettingChoice<double>(
                          label: '最大放大倍率',
                          currentValue: eraserMaxMultiplier(settings),
                          valueLabel: _multiplierLabel(
                            eraserMaxMultiplier(settings),
                          ),
                          itemBuilder: (_) => [
                            for (final value in eraserMaxMultipliers)
                              PopupMenuItem(
                                value: value,
                                child: Text(_multiplierLabel(value)),
                              ),
                          ],
                          onSelected: (v) => guarded(
                            context,
                            () => set('eraserMaxMultiplier', v),
                          ),
                        ),
                      ),
                      toggle(
                        '停留规整',
                        'shapeAssist',
                        true,
                        subtitle: '手指或笔画完后停留片刻，自动规整',
                      ),
                      toggle(
                        '对象移动辅助吸附',
                        'objectSnap',
                        true,
                        subtitle: '靠近页面中心或网格时轻微吸附',
                      ),
                    ],
                  ),
                  section(
                    '智能涂划删除',
                    () => [
                      toggle(
                        '启用智能涂划（实验性）',
                        'smartErase',
                        featureDefaults['smartErase']!,
                        subtitle: '仅删除未锁定笔迹，可撤销。',
                      ),
                      choice(
                        '灵敏度',
                        'scribbleSensitivity',
                        defaultScribbleSensitivity.name,
                        {
                          'conservative': '保守',
                          'standard': '普通',
                          'sensitive': '灵敏',
                        },
                      ),
                    ],
                  ),
                  section(
                    '笔触响应',
                    () => [
                      brushToggle('压感', 'pressureEnabled', brushValues),
                      brushToggle('速度变化', 'speedEnabled', brushValues),
                      brushToggle('倾角与侧锋', 'tiltEnabled', brushValues),
                      NotePresence(
                        visible: _brushResponseFailed,
                        axis: Axis.vertical,
                        alignment: Alignment.topLeft,
                        child: ListTile(
                          title: const Text('笔触设置未保存'),
                          trailing: TextButton(
                            onPressed: _flushBrushResponse,
                            child: const Text('重试'),
                          ),
                        ),
                      ),
                    ],
                  ),
                  section(
                    '画布与外观',
                    () => [
                      UtilitySection(
                        icon: LucideIcons.fileSliders,
                        label: '默认纸张',
                        expanded: _paperExpanded,
                        onPressed: () =>
                            setState(() => _paperExpanded = !_paperExpanded),
                        child: PaperStyleControls(
                          value: settings['defaultPaperStyle'] is Map
                              ? PaperStyle.fromJson(
                                  Map<String, dynamic>.from(
                                    settings['defaultPaperStyle'] as Map,
                                  ),
                                )
                              : PaperStyle(),
                          onChanged: (style) async {
                            final success = await guarded(context, () async {
                              await repo.saveSettings({
                                'defaultPaperStyle': style.toJson(),
                              });
                              return true;
                            });
                            if (mounted) setState(() {});
                            return success == true;
                          },
                        ),
                      ),
                      ListTile(
                        title: const Text('常用笔刷与工具栏固定'),
                        subtitle: const Text('固定、重命名或删除已保存的笔刷预设'),
                        trailing: const Icon(LucideIcons.chevronRightDir),
                        onTap: () async {
                          final result = await showBrushPresetsDialog(
                            context,
                            settings,
                          );
                          if (result != null && context.mounted) {
                            await guarded(
                              context,
                              () => repo.saveSettings(result),
                            );
                          }
                        },
                      ),
                      toggle('旋转角度吸附', 'angleSnap', true),
                      SettingChoice<int>(
                        label: '吸附角度步长',
                        currentValue: settings['snapStep'] as int? ?? 15,
                        valueLabel: '${settings['snapStep'] as int? ?? 15}°',
                        itemBuilder: (_) => [
                          for (final n in [15, 30, 45, 90])
                            PopupMenuItem(value: n, child: Text('$n°')),
                        ],
                        onSelected: (v) =>
                            guarded(context, () => set('snapStep', v)),
                      ),
                      toggle('紧凑工具栏', 'compactToolbar', true),
                      choice('浮动工具栏停靠', 'toolbarDock', 'top', {
                        'top': '顶部',
                        'bottom': '底部',
                        'left': '左侧',
                        'right': '右侧',
                      }),
                      toggle(
                        '左手布局',
                        'leftHanded',
                        false,
                        subtitle: '翻转工具排列与页面导航位置',
                      ),
                      choice('外观', 'theme', 'system', {
                        'system': '跟随系统',
                        'light': '浅色',
                        'dark': '深色',
                      }),
                      LibraryBackgroundSetting(
                        repository: repo,
                        enabled: !busy,
                        onBusyChanged: _setBusy,
                      ),
                      EditorWindowBackgroundSetting(
                        repository: repo,
                        enabled: !busy,
                        onBusyChanged: _setBusy,
                      ),
                    ],
                  ),
                  Builder(
                    builder: (context) {
                      final sync = NoteSyncScope.maybeOf(context);
                      if (sync == null || !sync.supported) {
                        return const SizedBox.shrink();
                      }
                      return section(
                        '设备发送',
                        () => [
                          ListTile(
                            key: const ValueKey('note-sync-open'),
                            leading: const Icon(LucideIcons.send),
                            title: const Text('发送到设备'),
                            trailing: const Icon(LucideIcons.chevronRight),
                            onTap: busy
                                ? null
                                : () => showNoteSyncPanel(
                                    context,
                                    sync,
                                    repository: repo,
                                  ),
                          ),
                        ],
                      );
                    },
                  ),
                  section(
                    '数据管理',
                    () => [
                      if (canInspectNoteStorage(repo))
                        ListTile(
                          key: const ValueKey('note-storage-open'),
                          leading: const Icon(LucideIcons.hardDrive),
                          title: const Text('存储明细'),
                          trailing: const Icon(LucideIcons.chevronRightDir),
                          onTap: busy
                              ? null
                              : () => showNoteStorageDialog(context, repo),
                        ),
                      if (!widget.closeOnReplace)
                        ListTile(
                          leading: Icon(
                            LucideIcons.brushCleaning,
                            color: noteDestructiveButtonStyleFor(context)
                                .foregroundColor!
                                .resolve({if (busy) WidgetState.disabled}),
                          ),
                          title: Text(
                            '清理未使用资源',
                            style: TextStyle(
                              color: noteDestructiveButtonStyleFor(context)
                                  .foregroundColor!
                                  .resolve({if (busy) WidgetState.disabled}),
                            ),
                          ),
                          subtitle: const Text('移除未被笔记、回收站或剪贴板引用的原始文件；保留恢复副本'),
                          onTap: busy
                              ? null
                              : () async {
                                  if (!await confirmAction(
                                        context,
                                        '清理未使用资源？',
                                        '仅清理没有笔记引用的资源。已保存笔记、回收站和上次恢复副本会保留。',
                                        action: '清理',
                                        destructive: true,
                                      ) ||
                                      !context.mounted) {
                                    return;
                                  }
                                  _setBusy(true);
                                  final count = await guarded(
                                    context,
                                    () => repo.collectUnusedAssets(
                                      retainedAssetIds: EditorController
                                          .sharedClipboard
                                          .objects
                                          .map((o) => o.assetId)
                                          .whereType<String>(),
                                    ),
                                  );
                                  if (context.mounted) {
                                    _setBusy(false);
                                    if (count != null) {
                                      showNotice(context, '已清理 $count 个未使用资源');
                                    }
                                  }
                                },
                        ),
                      ListTile(
                        leading: const Icon(LucideIcons.archiveRestore),
                        title: const Text('导出完整备份'),
                        subtitle: const Text('所有笔记、回收站、文件夹、原始资源、笔刷预设与设置'),
                        onTap: busy ? null : backup,
                      ),
                      ListTile(
                        leading: const Icon(LucideIcons.rotateCcw),
                        title: const Text('从备份恢复'),
                        subtitle: const Text('先校验，再选择合并或替换'),
                        onTap: busy ? null : restore,
                      ),
                      NotePresence(
                        visible: repo.hasRecoveryBackup,
                        axis: Axis.vertical,
                        alignment: Alignment.topLeft,
                        child: ListTile(
                          leading: const Icon(LucideIcons.archiveRestore),
                          title: const Text('恢复替换前的笔记库'),
                          onTap: busy
                              ? null
                              : () async {
                                  if (await confirmAction(
                                        context,
                                        '恢复替换前的内容？',
                                        '当前笔记库会切换到上次替换前保存的副本。',
                                      ) &&
                                      context.mounted) {
                                    if (!await _flushBrushResponse() ||
                                        !mounted) {
                                      return;
                                    }
                                    _setBusy(true);
                                    var restored = false;
                                    try {
                                      if (widget.beforeLibraryOperation
                                          case final prepare?) {
                                        await prepare();
                                      }
                                      if (!mounted || !context.mounted) return;
                                      await NoteWindows.withOtherEditors(
                                        context,
                                        repo,
                                        repo.restorePreviousBackup,
                                      );
                                      EditorController.sharedClipboard.clear();
                                      if (context.mounted) {
                                        showNotice(context, '已恢复替换前的笔记库');
                                        restored = true;
                                      }
                                    } catch (e) {
                                      if (context.mounted) {
                                        showNotice(context, '恢复失败：$e');
                                      }
                                    } finally {
                                      if (mounted) _setBusy(false);
                                    }
                                    if (restored &&
                                        widget.closeOnReplace &&
                                        mounted) {
                                      await _close();
                                    }
                                  }
                                },
                        ),
                      ),
                    ],
                  ),
                  section(
                    '关于冬冉Note',
                    () => [
                      const ListTile(
                        title: Text('冬冉Note · 0.4.2'),
                        subtitle: Text(
                          '支持 .dlnote 可编辑笔记与 .dlbackup 完整备份。\n笔记在本机保存，可主动发送截图和导出文件。',
                        ),
                      ),
                      ListTile(
                        title: const Text('开源许可'),
                        trailing: const Icon(LucideIcons.chevronRightDir),
                        onTap: () => showLicensePage(
                          context: context,
                          applicationName: '冬冉Note',
                          applicationVersion: '0.4.2',
                        ),
                      ),
                    ],
                  ),
                  if (!kReleaseMode)
                    section(
                      '开发者调试',
                      () => [
                        ListTile(
                          leading: const Icon(LucideIcons.notebookPen),
                          title: const Text('删除测试本'),
                          subtitle: const Text('三列表格 · 手动标注'),
                          onTap: () => showEraseDatasetDialog(context, repo),
                        ),
                        ListTile(
                          leading: const Icon(LucideIcons.activity),
                          title: const Text('触控调试'),
                          subtitle: Text(
                            settings['gestureAuditEnabled'] != false
                                ? '记录中 · 仅本地内存'
                                : '已关闭',
                          ),
                          onTap: () => showGestureAuditDialog(context, repo),
                        ),
                      ],
                    ),
                ],
              );
            },
          ),
          Positioned.fill(
            child: NoteBusyOverlay(visible: busy && !_waitingRestoreChoice),
          ),
        ],
      ),
    ),
  );
}
