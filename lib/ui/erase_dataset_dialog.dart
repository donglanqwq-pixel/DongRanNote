import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../core/erase_dataset.dart';
import '../core/ink.dart';
import '../core/interaction.dart';
import '../core/models.dart';
import '../data/library_repository.dart';
import 'common.dart';
import 'note_painter.dart';
import 'note_dialog.dart';
import 'note_dialog_route.dart';
import 'note_menu.dart' show NoteMenuButton, noteDestructiveButtonStyleFor;

const eraseTestStoreKey = LibraryRepository.eraseTestStoreKey;
bool _testBookOpen = false;
const _testBrushNames = {
  BrushKind.ballpoint: '圆珠笔',
  BrushKind.fountain: '钢笔',
  BrushKind.pencil: '铅笔',
  BrushKind.brush: '毛笔',
  BrushKind.highlighter: '荧光笔',
};
const _testModeNames = {
  EraseTestMode.partial: '右格：橡皮',
  EraseTestMode.whole: '右格：整笔擦',
  EraseTestMode.lasso: '右格：圈选删除',
};

Widget _testMenuLabel(String text) => Row(
  mainAxisSize: MainAxisSize.min,
  children: [
    Flexible(child: Text(text, overflow: TextOverflow.ellipsis)),
    const SizedBox(width: 8),
    const Icon(LucideIcons.chevronDown, size: 18),
  ],
);

Future<void> showEraseDatasetDialog(
  BuildContext context,
  LibraryRepository repository,
) async {
  if (_testBookOpen) return;
  _testBookOpen = true;
  try {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => EraseDatasetScreen(repository: repository),
      ),
    );
  } finally {
    _testBookOpen = false;
  }
}

/// A separate notebook: it cannot modify the user's ordinary notebooks.
class EraseDatasetScreen extends StatefulWidget {
  const EraseDatasetScreen({super.key, required this.repository});
  final LibraryRepository repository;
  @override
  State<EraseDatasetScreen> createState() => _EraseDatasetScreenState();
}

class _EraseDatasetScreenState extends State<EraseDatasetScreen>
    with WidgetsBindingObserver {
  EraseTestBook? book;
  final validatedRows = <EraseTestRow>{};
  String? error;
  bool saving = false, exporting = false, dirty = false, allowExit = false;
  double zoom = 1, radius = 12;
  EraseTestMode expectedMode = EraseTestMode.partial;
  Future<void>? pending;
  Timer? saveTimer;
  int activeCells = 0;
  bool leaving = false;
  Uint8List? preparedExport;
  int? preparedExportRevision;
  final deletedRows =
      <({EraseTestRow row, int index, EraseTestRow? placeholder})>[];
  int revision = 0, savedRevision = 0;
  final horizontal = ScrollController();
  final vertical = ScrollController();
  BrushPreset brush = const BrushPreset(
    kind: BrushKind.ballpoint,
    width: 3,
    pressureEnabled: true,
    speedEnabled: false,
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(load());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    saveTimer?.cancel();
    horizontal.dispose();
    vertical.dispose();
    super.dispose();
  }

  Future<void> load() async {
    try {
      final bytes = await widget.repository.readEraseTestBook();
      final loaded = bytes == null
          ? EraseTestBook()
          : EraseTestBook.fromBytes(bytes);
      if (mounted) {
        setState(() {
          book = loaded;
          validatedRows
            ..clear()
            ..addAll(loaded.rows);
        });
      }
    } catch (_) {
      if (mounted) setState(() => error = '测试本未能读取。原数据未覆盖，请重试。');
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      unawaited(flushSave(force: true));
    }
  }

  void save() {
    if (book == null || !mounted) return;
    setState(() {
      dirty = true;
      error = null;
    });
    if (revision - savedRevision >= 16 && activeCells == 0) {
      // Bounded bursts get a cooperative checkpoint even without a long pause.
      unawaited(flushSave());
    } else {
      scheduleSave();
    }
  }

  void scheduleSave() {
    if (!mounted) return;
    saveTimer?.cancel();
    // No JSON construction on pointer-up. Coalesce bursts and wait for a gap.
    saveTimer = Timer(const Duration(milliseconds: 400), () {
      if (activeCells == 0) unawaited(flushSave());
    });
  }

  Future<void> flushSave({bool force = false}) async {
    saveTimer?.cancel();
    if (pending != null) {
      await pending;
      if (force && dirty && error == null) await flushSave(force: true);
      return;
    }
    if (book == null || !dirty || (!force && activeCells > 0)) return;
    final completer = Completer<void>();
    pending = completer.future;
    if (mounted) setState(() => saving = true);
    try {
      do {
        final current = revision;
        final encoded = await book!.bytesCooperatively();
        await widget.repository.saveEraseTestBook(encoded);
        savedRevision = current;
        if (current == revision) dirty = false;
        error = null;
      } while (force && dirty);
    } catch (_) {
      dirty = true;
      error = '测试本未保存，请重试或导出后再离开。';
    } finally {
      saving = false;
      pending = null;
      completer.complete();
      if (mounted) {
        setState(() {});
        if (dirty && error == null && activeCells == 0) scheduleSave();
      }
    }
  }

  void inputActivity(bool active) {
    activeCells += active ? 1 : -1;
    if (activeCells < 0) activeCells = 0;
    if (active) {
      saveTimer?.cancel();
    } else if (activeCells == 0 && dirty) {
      scheduleSave();
    }
  }

  void change(VoidCallback action, {EraseTestRow? changedRow}) {
    try {
      final previous = book!.snapshot();
      final previousRows = List<EraseTestRow>.of(book!.rows);
      final previousDeletions = List.of(deletedRows);
      try {
        action();
        if (changedRow == null) {
          validatedRows.clear();
        } else {
          validatedRows.remove(changedRow);
        }
        book!.validate(unchangedRows: validatedRows);
        validatedRows
          ..clear()
          ..addAll(book!.rows);
      } catch (_) {
        // Keep widget keys, in-flight callbacks and deletion placeholders
        // attached to the same row objects after a rejected operation.
        for (var i = 0; i < previousRows.length; i++) {
          previousRows[i].restoreFrom(previous.rows[i]);
        }
        book!.rows
          ..clear()
          ..addAll(previousRows);
        deletedRows
          ..clear()
          ..addAll(previousDeletions);
        validatedRows
          ..clear()
          ..addAll(previousRows);
        setState(() {});
        rethrow;
      }
      revision++;
      preparedExport = null;
      preparedExportRevision = null;
      setState(() {});
      save();
    } catch (_) {
      if (mounted) showNotice(context, '操作未完成：请检查样本数量或先写原迹。');
    }
  }

  Future<void> leave() async {
    if (leaving) return;
    if (activeCells > 0) {
      showNotice(context, '请先抬笔，完成这一笔后再离开。');
      return;
    }
    leaving = true;
    await flushSave(force: true);
    if (!mounted) return;
    if (activeCells > 0) {
      leaving = false;
      showNotice(context, '请先抬笔，完成这一笔后再离开。');
      return;
    }
    if (savedRevision != revision && error == null) {
      leaving = false;
      scheduleSave();
      showNotice(context, '还有新的样本正在保存，请稍后再离开。');
      return;
    }
    if (dirty) {
      final discard = await showNoteDialog<bool>(
        context: context,
        builder: (context) => NoteDialog(
          title: '还有未保存的样本',
          content: const Text('请重试保存或先导出。放弃只会丢失未保存的更改。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('返回保存'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('放弃并离开'),
            ),
          ],
        ),
      );
      if (discard != true || !mounted) {
        leaving = false;
        return;
      }
    }
    setState(() => allowExit = true);
    Navigator.pop(context);
  }

  Future<void> export() async {
    if (book == null || exporting) return;
    if (activeCells > 0) {
      showNotice(context, '请先抬笔，再准备导出。');
      return;
    }
    final prepared = preparedExport;
    if (prepared != null && preparedExportRevision == revision) {
      // Enter the picker directly from this fresh button gesture. Encoding
      // before it would lose transient browser/iOS user activation.
      // Retire the preparation hint so a failure is visible immediately,
      // instead of waiting behind the now-obsolete "ready" snackbar.
      ScaffoldMessenger.of(context).clearSnackBars();
      setState(() => exporting = true);
      try {
        final saved = await FilePicker.platform.saveFile(
          fileName: 'DongRanNote-erase-tests.json',
          bytes: prepared,
          type: FileType.custom,
          allowedExtensions: ['json'],
        );
        if (mounted && saved != null) showNotice(context, '测试样本已导出。');
      } catch (_) {
        if (mounted) showNotice(context, '导出失败，请重试。');
      }
      if (mounted) setState(() => exporting = false);
      return;
    }
    if (!await confirmAction(
      context,
      '导出手写样本？',
      '包含三格笔迹和操作轨迹，可能含隐私。仅分享测试内容；不会自动上传。',
    )) {
      return;
    }
    if (!mounted) return;
    setState(() => exporting = true);
    final snapshotRevision = revision;
    try {
      final bytes = await book!.bytesCooperatively();
      if (mounted && snapshotRevision == revision) {
        setState(() {
          preparedExport = bytes;
          preparedExportRevision = snapshotRevision;
        });
        showNotice(context, '文件已准备好，点“保存导出文件”下载。');
      } else if (mounted) {
        showNotice(context, '准备期间样本已更新，请重新导出最新内容。');
      }
    } catch (_) {
      if (mounted) showNotice(context, '导出准备失败，请重试。');
    }
    if (mounted) setState(() => exporting = false);
  }

  Future<void> resetRow(EraseTestRow target) async {
    if (await confirmAction(
      context,
      '重置这一行？',
      '会清除这一行的原迹、删除轨迹和预期结果。其他行不变。',
      action: '重置',
      destructive: true,
    )) {
      if (!mounted) return;
      final index = book!.rows.indexOf(target);
      if (index >= 0) change(() => book!.rows[index] = EraseTestRow());
    }
  }

  void deleteRow(EraseTestRow target) {
    if (activeCells > 0) {
      showNotice(context, '请先抬笔，再删除这一行。');
      return;
    }
    final index = book!.rows.indexOf(target);
    if (index < 0) return;
    change(() {
      book!.rows.removeAt(index);
      final placeholder = book!.rows.isEmpty ? EraseTestRow() : null;
      if (placeholder != null) book!.rows.add(placeholder);
      deletedRows.add((row: target, index: index, placeholder: placeholder));
      if (deletedRows.length > EraseTestBook.maxRows) deletedRows.removeAt(0);
    });
  }

  void undoDelete() {
    if (deletedRows.isEmpty) return;
    final last = deletedRows.last;
    final placeholder = last.placeholder;
    final removePlaceholder =
        placeholder != null &&
        book!.rows.contains(placeholder) &&
        placeholder.original.isEmpty &&
        placeholder.traces.isEmpty &&
        placeholder.expectedEdits.isEmpty;
    if (!removePlaceholder && book!.rows.length >= EraseTestBook.maxRows) {
      showNotice(context, '已满 20 行，请先留出一行再恢复。');
      return;
    }
    change(() {
      if (removePlaceholder) book!.rows.remove(placeholder);
      book!.rows.insert(last.index.clamp(0, book!.rows.length), last.row);
    });
    if (book!.rows.contains(last.row)) setState(() => deletedRows.removeLast());
  }

  void duplicateRow(EraseTestRow target) {
    final index = book!.rows.indexOf(target);
    if (index < 0) return;
    final duplicate = target.copyOriginalTemplate();
    change(() => book!.rows.insert(index + 1, duplicate));
    if (!book!.rows.contains(duplicate)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !vertical.hasClients) return;
      // The new sample follows the source instead of appearing at the bottom.
      vertical.animateTo(
        (vertical.offset + EraseTestBook.cellSize.height * zoom).clamp(
          0.0,
          vertical.position.maxScrollExtent,
        ),
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
      );
    });
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: allowExit,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) unawaited(leave());
    },
    child: Scaffold(
      appBar: AppBar(
        title: const Text('删除测试本'),
        leading: IconButton(
          icon: const Icon(LucideIcons.arrowLeftDir),
          onPressed: leave,
        ),
        actions: [
          if (deletedRows.isNotEmpty)
            TextButton(onPressed: undoDelete, child: const Text('撤销删行')),
          TextButton(
            onPressed: book == null || exporting ? null : export,
            child: Text(preparedExport == null ? '导出' : '保存导出文件'),
          ),
        ],
      ),
      body: book == null
          ? Center(
              child: error == null
                  ? const CircularProgressIndicator()
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(error!),
                        TextButton(onPressed: load, child: const Text('重试')),
                      ],
                    ),
            )
          : Column(
              children: [
                Padding(
                  padding: const EdgeInsets.all(8),
                  child: Text(
                    '左格抬笔同步中、右格；复用原迹可添模板行。中格仅收轨迹，待后续识别；右格抬笔自动保存预期。\n'
                    '仅本地保存，普通导入与恢复不改变本表，也不含本表备份。清理网站数据会丢失，请导出。右格撤销与撤销删行仅限本次打开。',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
                if (error != null)
                  MaterialBanner(
                    content: Text(error!),
                    actions: [
                      TextButton(
                        onPressed: () {
                          error = null;
                          unawaited(flushSave(force: true));
                        },
                        child: const Text('重试保存'),
                      ),
                    ],
                  ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Wrap(
                    spacing: 12,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text('${book!.rows.length}/${EraseTestBook.maxRows} 行'),
                      Text(
                        saving
                            ? '保存中…'
                            : dirty
                            ? '未保存'
                            : '已保存',
                      ),
                      NoteMenuButton<BrushKind>(
                        tooltip: '原迹笔型',
                        isChoice: true,
                        currentValue: brush.kind,
                        child: _testMenuLabel(
                          '原迹：${_testBrushNames[brush.kind]}',
                        ),
                        itemBuilder: (_) => [
                          for (final entry in _testBrushNames.entries)
                            PopupMenuItem(
                              value: entry.key,
                              child: Text('原迹：${entry.value}'),
                            ),
                        ],
                        onSelected: (v) =>
                            setState(() => brush = brush.copyWith(kind: v)),
                      ),
                      SizedBox(
                        width: 155,
                        child: Row(
                          children: [
                            Text('笔宽 ${brush.width.round()}'),
                            Expanded(
                              child: Slider(
                                min: 1,
                                max: 24,
                                value: brush.width,
                                onChanged: (v) => setState(
                                  () => brush = brush.copyWith(width: v),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      NoteMenuButton<EraseTestMode>(
                        tooltip: '右格操作',
                        isChoice: true,
                        currentValue: expectedMode,
                        child: _testMenuLabel(_testModeNames[expectedMode]!),
                        itemBuilder: (_) => [
                          for (final entry in _testModeNames.entries)
                            PopupMenuItem(
                              value: entry.key,
                              child: Text(entry.value),
                            ),
                        ],
                        onSelected: (v) => setState(() => expectedMode = v),
                      ),
                      SizedBox(
                        width: 170,
                        child: Row(
                          children: [
                            Text('半径 ${radius.round()}'),
                            Expanded(
                              child: Slider(
                                min: 2,
                                max: 60,
                                value: radius,
                                onChanged: (v) => setState(() => radius = v),
                              ),
                            ),
                          ],
                        ),
                      ),
                      SizedBox(
                        width: 160,
                        child: Row(
                          children: [
                            Text('${(zoom * 100).round()}%'),
                            Expanded(
                              child: Slider(
                                min: .5,
                                max: 1.5,
                                value: zoom,
                                onChanged: (v) => setState(() => zoom = v),
                              ),
                            ),
                          ],
                        ),
                      ),
                      TextButton(
                        onPressed: book!.rows.length >= EraseTestBook.maxRows
                            ? null
                            : () =>
                                  change(() => book!.rows.add(EraseTestRow())),
                        child: const Text('添一行'),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: Scrollbar(
                    controller: horizontal,
                    thumbVisibility: true,
                    notificationPredicate: (n) =>
                        n.metrics.axis == Axis.horizontal,
                    child: SingleChildScrollView(
                      controller: horizontal,
                      scrollDirection: Axis.horizontal,
                      child: SizedBox(
                        width: (EraseTestBook.cellSize.width * zoom + 8) * 3,
                        child: Scrollbar(
                          controller: vertical,
                          thumbVisibility: true,
                          child: ListView.builder(
                            controller: vertical,
                            itemCount: book!.rows.length,
                            findChildIndexCallback: (key) {
                              if (key is! ObjectKey) return null;
                              final value = key.value;
                              if (value is! EraseTestRow) return null;
                              final index = book!.rows.indexOf(value);
                              return index < 0 ? null : index;
                            },
                            itemBuilder: (_, i) => KeyedSubtree(
                              key: ObjectKey(book!.rows[i]),
                              child: row(i),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
    ),
  );

  Widget row(int index) {
    final r = book!.rows[index];
    final width = EraseTestBook.cellSize.width * zoom;
    final drawBrush = brush;
    final drawRadius = radius, drawExpectedMode = expectedMode;
    Widget cell(int column, List<NoteObject> objects) => SizedBox(
      width: width + 8,
      child: Column(
        children: [
          Text(['原始笔迹', '删除轨迹', '预期保留'][column]),
          Padding(
            padding: const EdgeInsets.all(4),
            child: _TestCell(
              key: ValueKey(column),
              testKey: ValueKey('cell-$index-$column'),
              zoom: zoom,
              objects: List<NoteObject>.of(objects),
              traces: column == 1
                  ? List<EraseTestAction>.of(r.traces)
                  : const [],
              onActivity: inputActivity,
              locked: column == 0 && r.originalLocked,
              label: '第 ${index + 1} 行 ${column + 1} 格',
              onStroke: (points, micros) {
                if (!book!.rows.contains(r)) return;
                change(() {
                  if (column == 0) {
                    r.addOriginal(points, drawBrush);
                  } else {
                    final action = EraseTestAction(
                      points: points,
                      mode: column == 1 ? EraseTestMode.raw : drawExpectedMode,
                      radius: drawRadius,
                      brush: drawBrush.copyWith(color: 0xffd63846),
                      elapsedMicros: micros,
                    );
                    if (column == 1) {
                      r.addTrace(action);
                    } else {
                      r.addExpectedEdit(action);
                    }
                  }
                }, changedRow: r);
              },
            ),
          ),
          TextButton(
            onPressed: column == 0
                ? (r.originalLocked
                      ? null
                      : () => change(r.undoOriginal, changedRow: r))
                : column == 1
                ? () => change(r.undoTrace, changedRow: r)
                : (r.canUndoExpected
                      ? () => change(r.undoExpected, changedRow: r)
                      : null),
            child: const Text('撤销'),
          ),
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 12,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text('第 ${index + 1} 行'),
            TextButton(
              style: noteDestructiveButtonStyleFor(context),
              onPressed: () => resetRow(r),
              child: const Text('重置此行'),
            ),
            TextButton.icon(
              style: noteDestructiveButtonStyleFor(context),
              onPressed: () => deleteRow(r),
              icon: const Icon(LucideIcons.trash2, size: 16),
              label: const Text('删除此行'),
            ),
            if (r.traces.isNotEmpty &&
                !r.traces.any((t) => t.mode == EraseTestMode.raw))
              TextButton(
                onPressed: () => change(r.run, changedRow: r),
                style: noteDestructiveButtonStyleFor(context),
                child: const Text('运行几何删除'),
              ),
            if (r.actual != null)
              Text('几何结果 ${r.actual!.length} 笔 · ${r.actualMicros} μs（不含识别）'),
            TextButton(
              onPressed:
                  r.original.isEmpty ||
                      book!.rows.length >= EraseTestBook.maxRows
                  ? null
                  : () => duplicateRow(r),
              child: const Text('复用原迹'),
            ),
          ],
        ),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            cell(0, r.original),
            cell(1, r.original),
            cell(2, r.expected),
          ],
        ),
        const Divider(),
      ],
    );
  }
}

class _TestCell extends StatefulWidget {
  const _TestCell({
    super.key,
    required this.zoom,
    required this.testKey,
    required this.onActivity,
    required this.objects,
    required this.traces,
    required this.locked,
    required this.label,
    required this.onStroke,
  });
  final double zoom;
  final Key testKey;
  final ValueChanged<bool> onActivity;
  final List<NoteObject> objects;
  final List<EraseTestAction> traces;
  final bool locked;
  final String label;
  final void Function(List<InkPoint>, int) onStroke;
  @override
  State<_TestCell> createState() => _TestCellState();
}

class _PreviewNotifier extends ChangeNotifier {
  void changed() => notifyListeners();
}

class _TestCellState extends State<_TestCell> {
  final points = <InkPoint>[];
  final previewChanged = _PreviewNotifier();
  final previewPath = Path();
  int? pointer;
  final timer = Stopwatch();
  PointerSample? previousSample;
  void Function(List<InkPoint>, int)? completion;
  void add(PointerEvent e) {
    final p = e.localPosition / widget.zoom;
    if (!p.dx.isFinite || !p.dy.isFinite) return;
    final sample = PointerSample(
      pointer: e.pointer,
      position: Offset(
        p.dx.clamp(0, EraseTestBook.cellSize.width),
        p.dy.clamp(0, EraseTestBook.cellSize.height),
      ),
      timeStamp: e.timeStamp,
      pressure: e.pressureMax > e.pressureMin
          ? ((e.pressure - e.pressureMin) / (e.pressureMax - e.pressureMin))
                .clamp(0, 1)
          : .5,
      tilt: e.tilt,
      orientation: e.orientation,
    );
    if (!sample.position.dx.isFinite ||
        !sample.position.dy.isFinite ||
        !sample.pressure.isFinite ||
        !sample.tilt.isFinite ||
        !sample.orientation.isFinite) {
      return;
    }
    if (previousSample case final previous?) {
      if (!sample.isAfterOrDistinctFrom(previous)) return;
    }
    previousSample = sample;
    if (points.isEmpty) {
      previewPath.moveTo(sample.position.dx, sample.position.dy);
    } else {
      previewPath.lineTo(sample.position.dx, sample.position.dy);
    }
    points.add(
      InkPoint(
        sample.position.dx,
        sample.position.dy,
        time: sample.timeStamp.inMicroseconds / 1000,
        pressure: sample.pressure,
        tilt: sample.tilt,
        orientation: sample.orientation,
      ),
    );
  }

  void cancel() {
    final wasActive = pointer != null;
    pointer = null;
    points.clear();
    previewPath.reset();
    previousSample = null;
    completion = null;
    timer.stop();
    previewChanged.changed();
    if (wasActive) widget.onActivity(false);
  }

  @override
  void dispose() {
    // A removed/recycled cell must not keep autosave waiting forever.
    if (pointer != null) widget.onActivity(false);
    previewChanged.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant _TestCell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.zoom != widget.zoom || (!oldWidget.locked && widget.locked)) {
      cancel();
    }
  }

  @override
  Widget build(BuildContext context) => Semantics(
    key: widget.testKey,
    label: widget.label,
    child: GestureDetector(
      onPanStart: (_) {},
      onPanUpdate: (_) {},
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (e) {
          if (widget.locked) return;
          if (pointer != null) {
            cancel();
            return;
          }
          pointer = e.pointer;
          completion = widget.onStroke;
          points.clear();
          previewPath.reset();
          previousSample = null;
          timer
            ..reset()
            ..start();
          widget.onActivity(true);
          add(e);
          previewChanged.changed();
        },
        onPointerMove: (e) {
          if (pointer != e.pointer) return;
          if (points.length >= 10000) {
            showNotice(context, '单笔过长，已取消本笔。');
            cancel();
            return;
          }
          add(e);
          previewChanged.changed();
        },
        onPointerCancel: (e) {
          if (pointer == e.pointer) cancel();
        },
        onPointerUp: (e) {
          if (pointer != e.pointer) return;
          add(e);
          timer.stop();
          final finished = List<InkPoint>.of(points);
          final micros = timer.elapsedMicroseconds;
          final onStroke = completion;
          // Clear input ownership before synchronizing/processing the completed
          // row. A subsequent down never waits for persistence.
          cancel();
          onStroke?.call(finished, micros);
        },
        child: SizedBox.fromSize(
          size: EraseTestBook.cellSize * widget.zoom,
          child: Stack(
            fit: StackFit.expand,
            children: [
              RepaintBoundary(
                child: CustomPaint(
                  painter: _CellPainter(
                    widget.objects,
                    widget.traces,
                    widget.zoom,
                    widget.locked,
                  ),
                ),
              ),
              RepaintBoundary(
                child: CustomPaint(
                  painter: _PreviewPainter(
                    previewPath,
                    widget.zoom,
                    previewChanged,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _CellPainter extends CustomPainter {
  _CellPainter(this.objects, this.traces, this.zoom, this.locked);
  final List<NoteObject> objects;
  final List<EraseTestAction> traces;
  final double zoom;
  final bool locked;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    canvas.save();
    canvas.scale(zoom);
    canvas.clipRect(Offset.zero & EraseTestBook.cellSize);
    for (final object in objects) {
      canvas.save();
      applyObjectTransform(canvas, object);
      paintInk(canvas, object);
      canvas.restore();
    }
    void path(List<InkPoint> points, Color color) {
      if (points.isEmpty) return;
      final p = Path()..moveTo(points.first.x, points.first.y);
      for (final point in points.skip(1)) {
        p.lineTo(point.x, point.y);
      }
      canvas.drawPath(
        p,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..strokeCap = StrokeCap.round,
      );
    }

    for (final trace in traces) {
      path(trace.points, const Color(0xccd63846));
    }
    canvas.restore();
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..color = locked ? Colors.orange : Colors.grey
        ..style = PaintingStyle.stroke,
    );
  }

  @override
  bool shouldRepaint(covariant _CellPainter oldDelegate) =>
      zoom != oldDelegate.zoom ||
      locked != oldDelegate.locked ||
      !listEquals(objects, oldDelegate.objects) ||
      !listEquals(traces, oldDelegate.traces);
}

class _PreviewPainter extends CustomPainter {
  _PreviewPainter(this.path, this.zoom, Listenable repaint)
    : super(repaint: repaint);
  final Path path;
  final double zoom;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(zoom);
    canvas.clipRect(Offset.zero & EraseTestBook.cellSize);
    canvas.drawPath(
      path,
      Paint()
        ..color = const Color(0xff3975be)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(covariant _PreviewPainter oldDelegate) =>
      path != oldDelegate.path || zoom != oldDelegate.zoom;
}
