import 'dart:math' as math;
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import 'menu_motion.dart';

import 'package:flutter/scheduler.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../core/editor_controller.dart';
import '../core/models.dart';
import '../core/text_fonts.dart';
import 'note_dialog_route.dart';
import 'toolbar_popover.dart';
import 'note_color_controls.dart';
import 'note_dialog.dart';
import 'note_menu.dart' show NoteGlassSurface, NoteMenuButton;
import 'file_delivery_actions.dart';
import 'export_preview.dart';
import 'setting_choice.dart';
import '../data/export_service.dart';
import '../data/export_preferences.dart';

const brushNames = <BrushKind, String>{
  BrushKind.fountain: '钢笔',
  BrushKind.ballpoint: '圆珠笔',
  BrushKind.pencil: '铅笔',
  BrushKind.brush: '毛笔',
  BrushKind.highlighter: '荧光笔',
};
const shapeNames = <ShapeKind, String>{
  ShapeKind.line: '直线',
  ShapeKind.arrow: '箭头',
  ShapeKind.rectangle: '矩形',
  ShapeKind.circle: '圆',
  ShapeKind.ellipse: '椭圆',
  ShapeKind.triangle: '三角形',
  ShapeKind.parallelogram: '平行四边形',
  ShapeKind.trapezoid: '梯形',
};

/// An outlined field's floating label paints above its border. Reserve half its
/// scaled (75%) label height inside the scroll clip.
double _fieldLabelReserve(BuildContext context) =>
    MediaQuery.textScalerOf(context)
            .scale(Theme.of(context).textTheme.bodyLarge?.fontSize ?? 16) *
        .75 /
        2 +
    2;

InputDecoration _glassInput({String? label, String? hint}) =>
    InputDecoration(labelText: label, hintText: hint, filled: false);

Widget _menuValue(String value) => Row(
  mainAxisSize: MainAxisSize.min,
  children: [
    Flexible(child: Text(value)),
    const SizedBox(width: 4),
    const Icon(LucideIcons.chevronDown, size: 18),
  ],
);

class _TextFormattingRow extends StatelessWidget {
  const _TextFormattingRow({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      if (constraints.maxWidth < 260 ||
          MediaQuery.textScalerOf(context).scale(16) > 24) {
        return Wrap(
          spacing: 8,
          runSpacing: 6,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: children,
        );
      }
      Widget side(int index, Alignment alignment) => Expanded(
        child: Align(
          alignment: alignment,
          child: SizedBox(height: 44, child: children[index]),
        ),
      );
      return Row(
        key: const ValueKey('text-formatting-row'),
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          side(0, Alignment.centerLeft),
          SizedBox.square(dimension: 44, child: children[1]),
          side(2, Alignment.centerRight),
        ],
      );
    },
  );
}

/// A dismissed popover can be rebuilt without keeping a mounted TextField or
/// a live input connection. The editor persists this separately from content.
class TextDialogDraft {
  TextDialogDraft(NoteObject? object)
    : value = TextEditingValue(text: object?.text ?? ''),
      fontSize = object?.fontSize ?? 22,
      bold = object?.bold ?? false,
      align = object?.textAlign ?? 'left',
      family = object?.fontFamily ?? 'sans-serif',
      color = object?.color ?? 0xff29282d;

  TextEditingValue value;
  double fontSize;
  bool bold;
  String align, family;
  int color;
  bool discarded = false;
  VoidCallback? onChanged;

  Map<String, dynamic> toJson() => {
    'text': value.text,
    'baseOffset': value.selection.baseOffset,
    'extentOffset': value.selection.extentOffset,
    'fontSize': fontSize,
    'bold': bold,
    'align': align,
    'family': family,
    'color': color,
  };

  factory TextDialogDraft.fromJson(Map<String, dynamic> json) {
    final text = json['text'] as String;
    return TextDialogDraft(null)
      ..value = TextEditingValue(
        text: text,
        selection: TextSelection(
          baseOffset: (json['baseOffset'] as int).clamp(-1, text.length),
          extentOffset: (json['extentOffset'] as int).clamp(-1, text.length),
        ),
      )
      ..fontSize = (json['fontSize'] as num).toDouble()
      ..bold = json['bold'] as bool
      ..align = json['align'] as String
      ..family = json['family'] as String
      ..color = json['color'] as int;
  }
}

Future<NoteObject?> showTextDialog(
  BuildContext context, {
  NoteObject? object,
  TextDialogDraft? draft,
  Rect? anchor,
  Rect? toolbar,
  Axis axis = Axis.horizontal,
}) {
  final editing = draft ?? TextDialogDraft(object);
  return showNoteDialog<NoteObject>(
    context: context,
    anchor: anchor,
    toolbar: toolbar,
    axis: axis,
    builder: (_) => _TextDialog(object, editing),
  );
}

class _TextDialog extends StatefulWidget {
  const _TextDialog(this.object, this.draft);
  final NoteObject? object;
  final TextDialogDraft draft;
  @override
  State<_TextDialog> createState() => _TextDialogState();
}

class _TextDialogState extends State<_TextDialog> {
  late final draft = widget.draft;
  late final text = TextEditingController.fromValue(draft.value)
    ..addListener(_rememberText);

  void _rememberText() {
    // IME composing ranges belong to the old keyboard session.
    draft.value = text.value.copyWith(composing: TextRange.empty);
    draft.onChanged?.call();
  }

  void _change(VoidCallback update) {
    setState(update);
    draft.onChanged?.call();
  }

  @override
  void dispose() {
    text.dispose();
    super.dispose();
  }

  static const alignOptions = <(String, IconData, String)>[
    ('left', LucideIcons.alignLeft, '左对齐'),
    ('center', LucideIcons.alignCenter, '居中'),
    ('right', LucideIcons.alignRight, '右对齐'),
  ];

  String get fontLabel => noteFontLabel(draft.family);

  @override
  Widget build(BuildContext context) {
    final currentAlign = alignOptions.firstWhere(
      (option) => option.$1 == draft.align,
      orElse: () => alignOptions.first,
    );
    final foreground = NoteGlassSurface.foregroundOf(context);
    final secondary = NoteGlassSurface.secondaryForegroundOf(context);
    final accent = NoteGlassSurface.accentOf(context);
    final dialog = NoteDialog(
      width: 520,
      title: widget.object == null ? '插入文字' : '编辑文字',
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            key: const ValueKey('text-content'),
            controller: text,
            autofocus: true,
            minLines: 3,
            maxLines: 6,
            decoration: _glassInput(hint: '写点什么…'),
          ),
          const SizedBox(height: 10),
          LayoutBuilder(
            builder: (context, constraints) => SizedBox(
              width: constraints.maxWidth,
              child: _TextFormattingRow(
                children: [
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      minWidth: constraints.maxWidth >= 260 ? 112 : 0,
                      maxWidth: 220,
                    ),
                    child: NoteMenuButton<String>(
                      tooltip: '字体',
                      isChoice: true,
                      currentValue: switch (draft.family) {
                        noteSansFont => 'sans-serif',
                        noteSerifFont => 'serif',
                        noteMonoFont => 'monospace',
                        _ => draft.family,
                      },
                      child: _menuValue(fontLabel),
                      itemBuilder: (_) => [
                        const PopupMenuItem(
                          value: 'sans-serif',
                          child: Text('默认'),
                        ),
                        const PopupMenuItem(value: 'serif', child: Text('衬线')),
                        const PopupMenuItem(
                          value: 'monospace',
                          child: Text('等宽'),
                        ),
                        if (![
                          noteSansFont,
                          noteSerifFont,
                          noteMonoFont,
                          'sans-serif',
                          'serif',
                          'monospace',
                        ].contains(draft.family))
                          PopupMenuItem(
                            value: draft.family,
                            child: Text('${draft.family}（可用时）'),
                          ),
                      ],
                      onSelected: (v) => _change(() => draft.family = v),
                    ),
                  ),
                  Builder(
                    builder: (context) {
                      final selectedBg = accent == const Color(0xff3b82f6)
                          ? const Color(0xff2563eb)
                          : accent;
                      final selectedFg = selectedBg.computeLuminance() > .24
                          ? const Color(0xff171b23)
                          : Colors.white;
                      return IconButton.filledTonal(
                        tooltip: '粗体',
                        isSelected: draft.bold,
                        onPressed: () =>
                            _change(() => draft.bold = !draft.bold),
                        style: ButtonStyle(
                          backgroundColor: WidgetStateProperty.resolveWith(
                            (states) => states.contains(WidgetState.selected)
                                ? selectedBg
                                : foreground.withValues(alpha: .08),
                          ),
                          foregroundColor: WidgetStateProperty.resolveWith(
                            (states) => states.contains(WidgetState.selected)
                                ? selectedFg
                                : foreground,
                          ),
                          iconColor: WidgetStateProperty.resolveWith(
                            (states) => states.contains(WidgetState.selected)
                                ? selectedFg
                                : foreground,
                          ),
                        ),
                        icon: const Icon(LucideIcons.bold, size: 18),
                      );
                    },
                  ),
                  NoteMenuButton<String>(
                    tooltip: '文字对齐',
                    isChoice: true,
                    currentValue: draft.align,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Semantics(
                          label: currentAlign.$3,
                          child: Icon(currentAlign.$2, size: 18),
                        ),
                        const SizedBox(width: 4),
                        const Icon(LucideIcons.chevronDown, size: 16),
                      ],
                    ),
                    itemBuilder: (_) => [
                      for (final option in alignOptions)
                        PopupMenuItem(
                          value: option.$1,
                          child: Semantics(
                            label: option.$3,
                            excludeSemantics: true,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(option.$2, size: 17),
                                const SizedBox(width: 10),
                                Text(option.$3),
                              ],
                            ),
                          ),
                        ),
                    ],
                    onSelected: (v) => _change(() => draft.align = v),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Text(
                '字号',
                style: Theme.of(context).textTheme.labelSmall
                    ?.copyWith(color: secondary, fontWeight: FontWeight.w500),
              ),
              const Spacer(),
              Text(
                '${draft.fontSize.round()} pt',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: foreground,
                ),
              ),
            ],
          ),
          Slider(
            value: draft.fontSize.clamp(8, 96),
            min: 8,
            max: 96,
            onChanged: (v) => _change(() => draft.fontSize = v),
          ),
          const SizedBox(height: 10),
          NoteColorControls(
            initialColor: widget.object?.color ?? 0xff29282d,
            color: draft.color,
            keyPrefix: 'text',
            onChanged: (value) => _change(() => draft.color = value),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () {
            draft.discarded = true;
            closeToolbarPopover(context);
          },
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () {
            if (text.text.trim().isEmpty) return;
            final original =
                widget.object ??
                NoteObject(
                  id: newId('text'),
                  type: ObjectType.text,
                  position: const Offset(70, 90),
                  width: 330,
                  height: 180,
                );
            var height = original.height;
            if (widget.object == null) {
              final painter = TextPainter(
                text: TextSpan(
                  text: text.text,
                  style: noteTextStyle(
                    storedFamily: draft.family,
                    fontSize: draft.fontSize,
                    height: 1.4,
                  ),
                ),
                textDirection: TextDirection.ltr,
              )..layout(maxWidth: original.width);
              height = math.max(height, painter.height + 8);
              painter.dispose();
            }
            closeToolbarPopover(
              context,
              original.copyWith(
                text: text.text,
                fontSize: draft.fontSize,
                fontFamily: draft.family,
                bold: draft.bold,
                textAlign: draft.align,
                color: draft.color,
                height: height,
              ),
            );
          },
          child: const Text('完成'),
        ),
      ],
    );
    return TextFieldTapRegion(child: dialog);
  }
}

Future<NoteObject?> showPropertiesDialog(
  BuildContext context,
  NoteObject object, {
  Rect? anchor,
  Rect? toolbar,
  Axis axis = Axis.horizontal,
}) => showNoteDialog<NoteObject>(
  context: context,
  anchor: anchor,
  toolbar: toolbar,
  axis: axis,
  builder: (context) {
    var next = object;
    return StatefulBuilder(
      builder: (context, update) => NoteDialog(
        title: '对象属性',
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('不透明度 ${(next.opacity * 100).round()}%'),
            Slider(
              value: next.opacity,
              min: 0,
              max: 1,
              onChanged: (v) => update(() => next = next.copyWith(opacity: v)),
            ),
            if (object.type == ObjectType.shape ||
                object.type == ObjectType.ink) ...[
              Text('线宽 ${next.strokeWidth.toStringAsFixed(1)}'),
              Slider(
                key: const ValueKey('object-stroke-width'),
                value: next.strokeWidth.clamp(.5, 40),
                min: .5,
                max: 40,
                onChanged: (v) =>
                    update(() => next = next.copyWith(strokeWidth: v)),
              ),
              NoteColorControls(
                initialColor: object.color,
                color: next.color,
                keyPrefix: 'object',
                onChanged: (v) => update(() => next = next.copyWith(color: v)),
              ),
            ],
            if (object.type == ObjectType.shape) ...[
              SwitchListTile(
                title: const Text('填充图形'),
                value: next.fillColor != null,
                onChanged: (v) => update(
                  () => next = next.copyWith(fillColor: v ? next.color : null),
                ),
              ),
              SettingChoice<ShapeKind>(
                label: '图形类型',
                currentValue: next.shape,
                valueLabel: shapeNames[next.shape]!,
                padding: EdgeInsets.zero,
                itemBuilder: (_) => [
                  for (final s in ShapeKind.values)
                    PopupMenuItem(value: s, child: Text(shapeNames[s]!)),
                ],
                onSelected: (v) => update(() => next = next.copyWith(shape: v)),
              ),
            ],
            const SizedBox(height: 16),
            Text('旋转 ${rotationDegrees(next.rotation).round() % 360}°'),
            Slider(
              value: rotationDegrees(next.rotation),
              min: 0,
              max: 360,
              onChanged: (v) => update(
                () => next = next.copyWith(rotation: v * math.pi / 180),
              ),
            ),
            Text('缩放 ${(next.scaleX.abs() * 100).round()}%'),
            Slider(
              value: next.scaleX.abs().clamp(.1, 4),
              min: .1,
              max: 4,
              onChanged: (v) =>
                  update(() => next = next.copyWith(scaleX: v, scaleY: v)),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => closeToolbarPopover(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => closeToolbarPopover(context, next),
            child: const Text('应用'),
          ),
        ],
      ),
    );
  },
);

/// Palette taps are individual edits; one HSL drag is one undo transaction.
Future<void> showStrokeColorProperties(
  BuildContext context,
  EditorController editor, {
  Rect? anchor,
  Rect? toolbar,
  ValueChanged<VoidCallback?>? registerDismiss,
}) async {
  final edit = _StrokeColorEdit(editor);
  try {
    await showNoteDialog<void>(
      context: context,
      anchor: anchor,
      toolbar: toolbar,
      builder: (_) =>
          _StrokeColorProperties(edit: edit, registerDismiss: registerDismiss),
    );
  } finally {
    edit.finish();
  }
}

class _StrokeColorEdit {
  _StrokeColorEdit(this.editor) {
    ids = targets.map((o) => o.id).toSet();
    initialColor = color;
  }
  final EditorController editor;
  late final Set<String> ids;
  late final int? initialColor;
  Object? _transaction;
  Map<String, int> _before = {};
  List<NoteObject> get targets => editor.selectedObjects
      .where((o) => o.type == ObjectType.ink && !o.locked)
      .toList();
  bool get valid {
    final current = targets;
    return current.isNotEmpty &&
        current.length == ids.length &&
        current.every((o) => ids.contains(o.id));
  }

  int? get color {
    final colors = targets.map((o) => o.color).toSet();
    return colors.length == 1 ? colors.single : null;
  }

  void begin() {
    if (!valid || editor.hasTransaction) return;
    _before = {for (final o in targets) o.id: o.color};
    _transaction = editor.beginTransaction('笔画改色');
  }

  void change(int value) {
    if (!valid ||
        (editor.hasTransaction && !editor.ownsTransaction(_transaction))) {
      return;
    }
    editor.recolorSelectedStrokes(value);
  }

  void finish() {
    if (!editor.ownsTransaction(_transaction)) return;
    if (valid && targets.every((o) => _before[o.id] == o.color)) {
      editor.cancelTransaction();
    } else {
      editor.commitTransaction();
    }
    _transaction = null;
  }
}

class _StrokeColorProperties extends StatefulWidget {
  const _StrokeColorProperties({required this.edit, this.registerDismiss});
  final _StrokeColorEdit edit;
  final ValueChanged<VoidCallback?>? registerDismiss;
  @override
  State<_StrokeColorProperties> createState() => _StrokeColorPropertiesState();
}

class _StrokeColorPropertiesState extends State<_StrokeColorProperties> {
  VoidCallback? _stopListening;
  ToolbarPopoverSession? _session;
  int? _lastColor;
  bool _invalid = false;
  @override
  void initState() {
    super.initState();
    widget.registerDismiss?.call(_close);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final session = context
        .dependOnInheritedWidgetOfExactType<ToolbarPopoverScope>()
        ?.session;
    if (session == _session) return;
    _stopListening?.call();
    _session = session;
    _stopListening = session?.listenToClose(_finish);
  }

  void _finish() {
    if (SchedulerBinding.instance.schedulerPhase !=
        SchedulerPhase.persistentCallbacks) {
      widget.edit.finish();
    }
  }

  void _close() {
    _finish();
    closeToolbarPopover(context);
  }

  @override
  void dispose() {
    _stopListening?.call();
    widget.registerDismiss?.call(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.edit.editor,
    builder: (context, _) {
      final valid = !_invalid && widget.edit.valid;
      if (valid) {
        _lastColor = widget.edit.color;
      } else if (!_invalid) {
        _invalid = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _close();
        });
      }
      return IgnorePointer(
        ignoring: !valid,
        child: ExcludeFocus(
          excluding: !valid,
          child: ExcludeSemantics(
            excluding: !valid,
            child: NoteDialog(
              title: '笔画改色',
              titleTrailing: IconButton(
                tooltip: '关闭笔画改色',
                onPressed: _close,
                icon: const Icon(LucideIcons.x, size: 20),
              ),
              content: NoteColorControls(
                keyPrefix: 'stroke',
                initialColor: widget.edit.initialColor,
                color: _lastColor,
                onChanged: widget.edit.change,
                onChangeStart: widget.edit.begin,
                onChangeEnd: widget.edit.finish,
              ),
            ),
          ),
        ),
      );
    },
  );
}

/// The canvas shows a live draft, but closing commits the entire edit once.
Future<void> showImageProperties(
  BuildContext context,
  EditorController editor,
  NoteObject image, {
  Rect? anchor,
  Rect? toolbar,
  ValueChanged<VoidCallback?>? registerDismiss,
}) async {
  final edit = _ImagePropertiesEdit(editor, image);
  try {
    await showNoteDialog<void>(
      context: context,
      anchor: anchor,
      toolbar: toolbar,
      builder: (context) =>
          _ImageProperties(edit: edit, registerDismiss: registerDismiss),
    );
  } finally {
    if (context.mounted) edit.finish();
  }
}

class _ImagePropertiesEdit {
  _ImagePropertiesEdit(this.editor, this.image);
  final EditorController editor;
  final NoteObject image;
  Object? _transaction;

  NoteObject? get target {
    final current = editor.selectedObjects.singleOrNull;
    if (current == null ||
        current.id != image.id ||
        current.type != ObjectType.image ||
        current.locked) {
      return null;
    }
    return current;
  }

  void change(NoteObject Function(NoteObject) edit) {
    final current = target;
    if (current == null ||
        (editor.hasTransaction && !editor.ownsTransaction(_transaction))) {
      return;
    }
    final next = edit(current);
    if (identical(current, next)) return;
    if (!editor.ownsTransaction(_transaction)) {
      _transaction = editor.beginTransaction('图片属性');
    }
    editor.updateObject(next);
  }

  void finish() {
    if (!editor.ownsTransaction(_transaction)) return;
    final current = target;
    if (current != null &&
        current.imageBorder == image.imageBorder &&
        current.color == image.color &&
        current.strokeWidth == image.strokeWidth &&
        current.opacity == image.opacity &&
        current.rotation == image.rotation &&
        (current.scaleX - image.scaleX).abs() < 1e-9 &&
        (current.scaleY - image.scaleY).abs() < 1e-9) {
      editor.cancelTransaction();
    } else {
      editor.commitTransaction();
    }
  }
}

class _ImageProperties extends StatefulWidget {
  const _ImageProperties({required this.edit, this.registerDismiss});

  final _ImagePropertiesEdit edit;
  final ValueChanged<VoidCallback?>? registerDismiss;

  @override
  State<_ImageProperties> createState() => _ImagePropertiesState();
}

class _ImagePropertiesState extends State<_ImageProperties> {
  NoteObject? _lastTarget;
  bool _targetInvalid = false;
  ToolbarPopoverSession? _session;
  VoidCallback? _stopListening;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final session = context
        .dependOnInheritedWidgetOfExactType<ToolbarPopoverScope>()
        ?.session;
    if (session == _session) return;
    _stopListening?.call();
    _session = session;
    _stopListening = session?.listenToClose(_finish);
  }

  void _finish() {
    // A layout/route teardown can dismiss the session during build. Foreground
    // input always finishes synchronously; teardown uses the same end-of-frame
    // completion as a modal result to avoid notifying a rebuilding editor.
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      return;
    }
    widget.edit.finish();
  }

  // Let lifecycle exits close the surface and commit before cancelling canvas
  // input. Do not pop a route that has already started its exit.
  void _close() {
    final session = context
        .getInheritedWidgetOfExactType<ToolbarPopoverScope>();
    if (session != null) {
      session.session.close();
    } else if (ModalRoute.isCurrentOf(context) == true) {
      widget.edit.finish();
      closeToolbarPopover(context);
    }
  }

  @override
  void initState() {
    super.initState();
    widget.registerDismiss?.call(_close);
  }

  @override
  void dispose() {
    _stopListening?.call();
    widget.registerDismiss?.call(null);
    super.dispose();
  }

  void _edit(NoteObject Function(NoteObject) edit) => widget.edit.change(edit);

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.edit.editor,
    builder: (context, _) {
      final target = widget.edit.target;
      if (target != null) {
        _lastTarget = target;
      } else if (!_targetInvalid) {
        _targetInvalid = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _close();
        });
      }
      final image = _lastTarget;
      if (image == null) return const SizedBox.shrink();
      final ink = Color(image.color);
      final neutral = NoteColorSlider.neutralTrack(context);
      return IgnorePointer(
        ignoring: _targetInvalid,
        child: ExcludeFocus(
          excluding: _targetInvalid,
          child: ExcludeSemantics(
            excluding: _targetInvalid,
            child: NoteDialog(
              title: '对象属性',
              titleTrailing: IconButton(
                tooltip: '关闭对象属性',
                onPressed: _close,
                icon: const Icon(LucideIcons.x, size: 20),
              ),
              content: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  SwitchListTile(
                    key: const ValueKey('image-border-enabled'),
                    contentPadding: EdgeInsets.zero,
                    title: const Text('图片边框'),
                    value: image.imageBorder,
                    onChanged: (v) => _edit(
                      (o) =>
                          v == o.imageBorder ? o : o.copyWith(imageBorder: v),
                    ),
                  ),
                  const SizedBox(height: 8),
                  NotePresence(
                    visible: image.imageBorder,
                    axis: Axis.vertical,
                    alignment: Alignment.topLeft,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        NoteColorControls(
                          initialColor: widget.edit.image.color,
                          color: image.color,
                          keyPrefix: 'object',
                          onChanged: (v) => _edit(
                            (o) => v == o.color ? o : o.copyWith(color: v),
                          ),
                        ),
                        const SizedBox(height: 14),
                      ],
                    ),
                  ),
                  NoteColorSlider(
                    label: '不透明度',
                    sliderKey: const ValueKey('object-opacity'),
                    value: image.opacity,
                    displayValue: '${(image.opacity * 100).round()}%',
                    colors: [ink.withValues(alpha: 0), ink],
                    onChanged: (v) => _edit(
                      (o) => v == o.opacity ? o : o.copyWith(opacity: v),
                    ),
                  ),
                  NotePresence(
                    visible: image.imageBorder,
                    axis: Axis.vertical,
                    alignment: Alignment.topLeft,
                    child: NoteColorSlider(
                      label: '线宽',
                      sliderKey: const ValueKey('object-stroke-width'),
                      value: image.strokeWidth,
                      min: .5,
                      max: 40,
                      displayValue: image.strokeWidth.toStringAsFixed(1),
                      colors: neutral,
                      onChanged: (v) => _edit(
                        (o) =>
                            v == o.strokeWidth ? o : o.copyWith(strokeWidth: v),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  NoteColorSlider(
                    label: '旋转',
                    sliderKey: const ValueKey('object-rotation'),
                    value: rotationDegrees(image.rotation),
                    min: 0,
                    max: 360,
                    displayValue:
                        '${rotationDegrees(image.rotation).round() % 360}°',
                    colors: neutral,
                    onChanged: (v) => _edit((o) {
                      final radians = v * math.pi / 180;
                      return radians == o.rotation
                          ? o
                          : o.copyWith(rotation: radians);
                    }),
                  ),
                  NoteColorSlider(
                    label: '缩放',
                    value: image.scaleX.abs(),
                    min: .1,
                    max: 4,
                    displayValue: '${(image.scaleX.abs() * 100).round()}%',
                    colors: neutral,
                    onChanged: (v) => _edit((o) {
                      if (v == o.scaleX.abs()) return o;
                      final ratio = v / o.scaleX.abs();
                      return o.copyWith(
                        scaleX: o.scaleX * ratio,
                        scaleY: o.scaleY * ratio,
                      );
                    }),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}

class ExportRequest {
  const ExportRequest(
    this.options,
    this.filename,
    this.share, {
    this.range = 'all',
  });
  final ExportOptions options;

  /// File base name without an output extension.
  final String filename;
  final bool share;
  final String range;

  ExportPreferences get preferences =>
      ExportPreferences(options: options, range: range);
}

Future<void> showExportDialog(
  BuildContext context,
  Notebook note,
  int? currentPage, {
  required Future<PreparedNoteFile?> Function(ExportRequest request) prepare,
  Future<Uint8List> Function(NotePage page, ExportOptions options)? preview,
  ExportPreferences preferences = const ExportPreferences(),
  Rect? anchor,
  Rect? toolbar,
  Axis axis = Axis.horizontal,
}) async {
  await showNoteDialog<void>(
    context: context,
    anchor: anchor,
    toolbar: toolbar,
    axis: axis,
    builder: (_) =>
        _ExportDialog(note, currentPage, preferences, prepare, preview),
  );
}

class _ExportDialog extends StatefulWidget {
  const _ExportDialog(
    this.note,
    this.current,
    this.preferences,
    this.prepare,
    this.preview,
  );
  final Future<PreparedNoteFile?> Function(ExportRequest request) prepare;
  final Future<Uint8List> Function(NotePage page, ExportOptions options)?
  preview;
  final ExportPreferences preferences;
  final Notebook note;
  final int? current;
  @override
  State<_ExportDialog> createState() => _ExportDialogState();
}

class _ExportDialogState extends State<_ExportDialog> {
  ExportFormat format = ExportFormat.pdf;
  String range = 'all';
  bool background = true, watermark = false, busy = false;
  PaperTheme paperTheme = PaperTheme.original;
  bool adaptInkLightness = true, adjustPdfBackground = false;
  double scale = 2, opacity = .35, size = 12, margin = 18;
  int quality = 90;
  String? filenameError, pagesError;
  final filenameFocus = FocusNode(), pagesFocus = FocusNode();
  final filenameKey = GlobalKey(), pagesKey = GlobalKey();
  late final filename = TextEditingController(text: widget.note.title),
      pages = TextEditingController(),
      brand = TextEditingController(text: '冬冉Note');
  @override
  void initState() {
    super.initState();
    final saved = widget.preferences;
    final options = saved.options;
    format = options.format;
    range = saved.range == 'current' && widget.current == null
        ? 'all'
        : saved.range;
    background = options.includeBackground;
    paperTheme = options.paperTheme;
    adaptInkLightness = options.adaptInkLightness;
    adjustPdfBackground = options.adjustPdfBackground;
    watermark = options.watermark;
    scale = options.scale;
    quality = options.quality;
    opacity = options.watermarkOpacity;
    size = options.watermarkSize;
    margin = options.watermarkMargin;
    brand.text = options.watermarkText;
  }

  ExportOptions _options([List<int> indices = const []]) => ExportOptions(
    format: format,
    pageIndices: indices,
    scale: scale,
    quality: quality,
    includeBackground: background,
    watermark: watermark,
    watermarkText: brand.text,
    watermarkOpacity: opacity,
    watermarkSize: size,
    watermarkMargin: margin,
    paperTheme: paperTheme,
    adaptInkLightness: adaptInkLightness,
    adjustPdfBackground: adjustPdfBackground,
  );

  List<({int number, NotePage page})>? get _previewPages {
    List<int> indices;
    if (range == 'current') {
      indices = [widget.current!];
    } else if (range == 'range') {
      if (pages.text.trim().isEmpty) return null;
      try {
        indices = parsePageRange(pages.text, widget.note.pages.length);
      } on FormatException {
        return null;
      }
    } else {
      indices = List.generate(widget.note.pages.length, (i) => i);
    }
    return [
      for (final index in indices)
        if (!widget.note.pages[index].isBlank)
          (number: index + 1, page: widget.note.pages[index]),
    ];
  }

  // Remove only recognized output suffixes. Dots inside titles are preserved.
  String get _fileBase => filename.text
      .trim()
      .replaceFirst(
        RegExp(r'(?:\.(?:pdf|png|jpe?g|zip))+$', caseSensitive: false),
        '',
      )
      .trim();

  void _locateField(GlobalKey key, FocusNode focus) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      focus.requestFocus();
      final fieldContext = key.currentContext;
      if (fieldContext != null) {
        Scrollable.ensureVisible(
          fieldContext,
          alignment: .5,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeInOutCubic,
        );
      }
    });
  }

  Future<PreparedNoteFile?> _prepare(bool share) async {
    String? invalidPages;
    var indices = <int>[];
    try {
      if (range == 'range' && pages.text.trim().isEmpty) {
        throw const FormatException('请输入页码。');
      }
      indices = range == 'current'
          ? [widget.current!]
          : range == 'all'
          ? <int>[]
          : parsePageRange(pages.text, widget.note.pages.length);
    } on FormatException catch (error) {
      invalidPages = error.message;
    }
    final invalidName = _fileBase.isEmpty ? '请输入文件名。' : null;
    setState(() {
      filenameError = invalidName;
      pagesError = invalidPages;
    });
    if (invalidName != null) {
      _locateField(filenameKey, filenameFocus);
      return null;
    }
    if (invalidPages != null) {
      _locateField(pagesKey, pagesFocus);
      return null;
    }
    // FileDeliveryActions keeps generation errors beside the fixed actions.
    return widget.prepare(
      ExportRequest(_options(indices), _fileBase, share, range: range),
    );
  }

  @override
  void dispose() {
    filename.dispose();
    pages.dispose();
    brand.dispose();
    filenameFocus.dispose();
    pagesFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pageCount = widget.note.pages.where((p) => !p.isBlank).length;
    final rangeLabel = range == 'current'
        ? '当前页（${widget.current! + 1}）'
        : range == 'range'
        ? '指定页码'
        : '整本（$pageCount 页内容）';
    final previewPages = _previewPages;
    final imageCount = previewPages?.length;
    final extension = format != ExportFormat.pdf && (imageCount ?? 0) > 1
        ? 'zip'
        : format.name;
    final outputLabel = _fileBase.isEmpty
        ? null
        : '输出：$_fileBase.$extension${extension == 'zip' ? ' · $imageCount 张 ${format.name.toUpperCase()}' : ''}';
    final scaleLabel = '${scale.toInt()}× (${(scale * 72).toInt()} dpi)';
    return ToolbarPopoverBackScope(
      canPop: !busy,
      child: NoteDialog(
        width: 540,
        title: '导出笔记',
        content: AbsorbPointer(
          absorbing: busy,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.preview != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: ExportPreviewStrip(
                    pages: previewPages ?? const [],
                    emptyMessage: previewPages == null
                        ? '请输入有效页码'
                        : '所选页面没有可导出的内容',
                    options: _options(),
                    render: widget.preview!,
                  ),
                ),
              SizedBox(height: _fieldLabelReserve(context)),
              TextField(
                key: filenameKey,
                controller: filename,
                focusNode: filenameFocus,
                onChanged: (_) => setState(() => filenameError = null),
                decoration: _glassInput(label: '文件名称').copyWith(
                  errorText: filenameError,
                  errorMaxLines: 3,
                  helperText: outputLabel,
                  helperMaxLines: 3,
                ),
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final f in ExportFormat.values)
                    ChoiceChip(
                      key: ValueKey('export-format-${f.name}'),
                      showCheckmark: false,
                      avatar: format == f
                          ? const Icon(LucideIcons.check, size: 18)
                          : null,
                      label: Text(f.name.toUpperCase(), softWrap: false),
                      selected: format == f,
                      onSelected: (_) => setState(() => format = f),
                    ),
                ],
              ),
              const SizedBox(height: 14),
              SettingChoice<PaperTheme>(
                label: '纸张主题',
                currentValue: paperTheme,
                padding: EdgeInsets.zero,
                valueLabel: switch (paperTheme) {
                  PaperTheme.original => '跟随笔记',
                  PaperTheme.light => '亮色',
                  PaperTheme.dark => '暗色',
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(
                    value: PaperTheme.original,
                    child: Text('跟随笔记'),
                  ),
                  PopupMenuItem(value: PaperTheme.light, child: Text('亮色')),
                  PopupMenuItem(value: PaperTheme.dark, child: Text('暗色')),
                ],
                onSelected: (value) => setState(() => paperTheme = value),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('调整笔迹亮度'),
                value: adaptInkLightness,
                onChanged: (value) => setState(() => adaptInkLightness = value),
              ),
              if (widget.note.pages.any(
                (page) => page.background.kind == BackgroundKind.pdf,
              ))
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('PDF 底稿跟随亮暗'),
                  value: adjustPdfBackground,
                  onChanged: (value) =>
                      setState(() => adjustPdfBackground = value),
                ),
              SettingChoice<String>(
                label: '导出范围',
                currentValue: range,
                valueLabel: rangeLabel,
                padding: EdgeInsets.zero,
                itemBuilder: (_) => [
                  if (widget.current != null)
                    PopupMenuItem(
                      value: 'current',
                      child: Text('当前页（${widget.current! + 1}）'),
                    ),
                  PopupMenuItem(
                    value: 'all',
                    child: Text('整本（$pageCount 页内容）'),
                  ),
                  const PopupMenuItem(value: 'range', child: Text('指定页码')),
                ],
                onSelected: (v) => setState(() {
                  range = v;
                  pagesError = null;
                }),
              ),
              NotePresence(
                visible: range == 'range',
                axis: Axis.vertical,
                alignment: Alignment.topLeft,
                child: Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: TextField(
                    key: pagesKey,
                    controller: pages,
                    focusNode: pagesFocus,
                    onChanged: (_) => setState(() => pagesError = null),
                    decoration: _glassInput(
                      label: '页码范围',
                      hint: '例如：1-3,5,8',
                    ).copyWith(errorText: pagesError, errorMaxLines: 3),
                  ),
                ),
              ),
              SettingChoice<double>(
                label: '图像分辨率',
                currentValue: scale,
                valueLabel: scaleLabel,
                padding: EdgeInsets.zero,
                itemBuilder: (_) => [
                  for (final n in [1.0, 2.0, 3.0, 4.0])
                    PopupMenuItem(
                      value: n,
                      child: Text('${n.toInt()}× (${(n * 72).toInt()} dpi)'),
                    ),
                ],
                onSelected: (v) => setState(() => scale = v),
              ),
              const SizedBox(height: 8),
              NotePresence(
                visible: format == ExportFormat.jpg,
                axis: Axis.vertical,
                alignment: Alignment.topLeft,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text('JPG 质量 $quality'),
                    Slider(
                      value: quality.toDouble(),
                      min: 40,
                      max: 100,
                      divisions: 60,
                      onChanged: (v) => setState(() => quality = v.round()),
                    ),
                  ],
                ),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('包含纸张与底稿'),
                subtitle: format == ExportFormat.pdf
                    ? null
                    : Text(
                        format == ExportFormat.png ? '关闭时输出透明背景' : '关闭时使用白色底色',
                      ),
                value: background,
                onChanged: (v) => setState(() => background = v),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('右下角品牌水印'),
                value: watermark,
                onChanged: (v) => setState(() => watermark = v),
              ),
              NotePresence(
                visible: watermark,
                axis: Axis.vertical,
                alignment: Alignment.topLeft,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextField(
                      controller: brand,
                      onChanged: (_) => setState(() {}),
                      decoration: _glassInput(label: '水印文字'),
                    ),
                    Text('水印大小 ${size.round()} pt'),
                    Slider(
                      value: size,
                      min: 8,
                      max: 40,
                      onChanged: (v) => setState(() => size = v),
                    ),
                    Text('边距 ${margin.round()} pt'),
                    Slider(
                      value: margin,
                      min: 4,
                      max: 60,
                      onChanged: (v) => setState(() => margin = v),
                    ),
                    Text('不透明度 ${(opacity * 100).round()}%'),
                    Slider(
                      value: opacity,
                      min: .1,
                      max: 1,
                      onChanged: (v) => setState(() => opacity = v),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: busy ? null : () => closeToolbarPopover(context),
            child: const Text('取消'),
          ),
          FileDeliveryActions(
            onBusyChanged: (value) {
              if (mounted) setState(() => busy = value);
            },
            prepare: _prepare,
          ),
        ],
      ),
    );
  }
}
