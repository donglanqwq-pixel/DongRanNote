// In-application UI driver for two real Windows Runner processes. This does not
// activate desktop windows or send input to other applications.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/platform/note_sync_controller.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';

class NoteSyncWindowUi {
  NoteSyncWindowUi(this.binding, this.controller, this.output);
  final WidgetsBinding binding;
  final NoteSyncController controller;
  final Directory output;
  final boundary = GlobalKey();
  late final driver = LiveWidgetController(binding);

  // Only for the isolated Windows Runner. Observe the existing tree without
  // enabling accessibility, changing it or recording user-facing strings.
  void traceSemantics() {
    if (!const bool.fromEnvironment('NOTE_TRACE_WINDOW_SEMANTICS')) return;
    final owner = boundary.currentContext
        ?.findRenderObject()
        ?.owner
        ?.semanticsOwner;
    if (owner == null) {
      stderr.writeln('NoteAX: no active tree');
      return;
    }
    var previous = <int, String>{};
    void inspect() {
      final nodes = <int, String>{};
      bool visit(SemanticsNode node) {
        final r = node.rect;
        final order = node
            .debugListChildrenInOrder(DebugSemanticsDumpOrder.traversalOrder)
            .map((child) => child.id)
            .join(',');
        nodes[node.id] =
            '${node.parent?.id}:${r.width.round()}x${r.height.round()}'
            ':${node.isMergedIntoParent ? 'merged' : 'own'}:${node.label.length}'
            ':${node.traversalChildIdentifier != null ? 'portal' : 'local'}'
            ':[$order]';
        node.visitChildren(visit);
        return true;
      }

      final root = owner.rootSemanticsNode;
      if (root != null) visit(root);
      final changes = [
        for (final id in previous.keys)
          if (!nodes.containsKey(id)) '-$id',
        for (final e in nodes.entries)
          if (previous[e.key] != e.value) '${e.key}=${e.value}',
      ];
      if (changes.isNotEmpty) stderr.writeln('NoteAX: ${changes.join(' ')}');
      previous = nodes;
    }

    owner.addListener(inspect);
    inspect();
  }

  Future<void> frame() => driver.pump(const Duration(milliseconds: 400));

  Future<void> waitFor(
    bool Function() condition,
    String label, {
    bool settle = true,
  }) async {
    final deadline = DateTime.now().add(const Duration(seconds: 30));
    while (!condition()) {
      if (DateTime.now().isAfter(deadline)) {
        throw StateError('$label: ${controller.failure}');
      }
      await driver.pump(const Duration(milliseconds: 50));
    }
    if (settle) await frame();
  }

  Future<void> tap(Finder finder) async {
    if (finder.evaluate().isEmpty) {
      await driver.scrollUntilVisible(
        finder,
        300,
        scrollable: find.byType(Scrollable).first,
        duration: const Duration(milliseconds: 100),
      );
      await frame();
    }
    if (finder.evaluate().length != 1) {
      throw StateError('Expected one visible control: $finder');
    }
    await driver.ensureVisible(finder);
    await frame();
    await driver.tap(finder);
    await frame();
  }

  Future<void> open() async {
    await tap(find.text('设置'));
    await tap(find.byKey(const ValueKey('note-sync-open')));
  }

  Future<void> register(String origin, String name) async {
    if (!controller.registered) {
      await tap(find.text('扫码登录'));
    }
    await waitFor(
      () => controller.registered && !controller.busy,
      'isolated window fixture enrollment',
    );
    if (find.byKey(const ValueKey('note-sync-secret')).evaluate().isNotEmpty) {
      throw StateError('Enrollment secret remains on screen');
    }
  }

  Future<void> refresh() async {
    await tap(find.byKey(const ValueKey('note-sync-refresh')));
    await waitFor(() => !controller.busy, 'window UI refresh');
  }

  Future<void> targets(List<String> installations) async {
    final wanted = installations.toSet();
    for (final device in [...controller.devices, ...controller.targets]) {
      final selected = controller.targets.any(
        (row) => row.installationId == device.installationId,
      );
      if (selected == wanted.contains(device.installationId)) continue;
      await tap(
        find.byKey(
          ValueKey((
            'note-sync-send',
            (
              device.deviceId,
              device.applicationId,
              device.installationId,
              device.spaceId,
            ),
          )),
        ),
      );
      await waitFor(() => !controller.busy, 'window UI selection');
    }
    if (!setEquals(
      controller.targets.map((row) => row.installationId).toSet(),
      wanted,
    )) {
      throw StateError('Window UI target selection mismatch');
    }
  }

  Future<void> approve(String installation) async {
    if (controller.devices.single.installationId != installation) {
      throw StateError('Unexpected approval installation');
    }
    await tap(find.text('允许写入').first);
    await tap(find.text('允许写入').last);
    await waitFor(
      () =>
          !controller.busy &&
          controller.writableInstallations.contains(installation),
      'window UI approval',
    );
  }

  Future<void> synchronize() async {
    await tap(find.byKey(const ValueKey('note-sync-now')));
    await waitFor(() => !controller.busy, 'window UI synchronize');
  }

  Future<void> library() async {
    if (find.byKey(const ValueKey('note-sync-back')).evaluate().isNotEmpty) {
      await tap(find.byKey(const ValueKey('note-sync-back')));
    }
    if (find.text('设置').evaluate().isEmpty) {
      await tap(find.byTooltip('返回'));
    }
  }

  Future<void> createNote(String title) async {
    await library();
    await tap(find.byTooltip('新建笔记').first);
    final field =
        find.byKey(const ValueKey('new-note-name')).evaluate().single.widget
            as TextField;
    field.controller!.text = title;
    await frame();
    await tap(find.text('开始写').last);
    await waitFor(
      () => find.byKey(const ValueKey('note-canvas')).evaluate().isNotEmpty,
      'created note editor',
    );
    final canvas = find.byKey(const ValueKey('note-canvas'));
    await driver.dragFrom(
      driver.getCenter(canvas) - const Offset(90, 0),
      const Offset(160, 70),
      kind: ui.PointerDeviceKind.stylus,
    );
    await frame();
    await capture('created-note-editor');
    await leaveEditor();
  }

  Future<void> leaveEditor() async {
    // Automatic saving can insert or remove the sync indicator just as the
    // user leaves. The toolbar rejects taps only while its cells are moving.
    // Check the actual hit target immediately before each single tap.
    Future<void> press(Finder control, String label) async {
      final hit = control.hitTestable();
      await waitFor(() => hit.evaluate().length == 1, label, settle: false);
      await driver.tap(hit);
    }

    final back = find.byTooltip('返回笔记库');
    if (back.evaluate().isEmpty) {
      final more = find.byTooltip('更多工具');
      await driver.ensureVisible(more);
      await press(more, 'more tools ready');
    }
    await press(back, 'return to library ready');
    await waitFor(
      () => find.byKey(const ValueKey('note-canvas')).evaluate().isEmpty,
      'saved editor returned to library',
    );
  }

  Future<void> openNote(String title) async {
    await library();
    await tap(find.text(title).first);
    await waitFor(
      () => find.byKey(const ValueKey('note-canvas')).evaluate().isNotEmpty,
      'received note editor',
    );
    await capture('received-note-editor');
    await leaveEditor();
  }

  Object? _parkedEditor;

  NoteCanvas get _activeCanvas =>
      find.byType(NoteCanvas).evaluate().single.widget as NoteCanvas;

  // Keep the received page mounted through a simulated OS checkpoint. A
  // successful repository read alone doesn't prove the user can see the edit.
  Future<Map<String, Object?>> openResumePage(
    String folder,
    String note,
  ) async {
    await tap(find.byKey(ValueKey('folder-card-$folder')));
    await tap(find.byKey(ValueKey('note-card-$note')));
    await waitFor(
      () => find.byType(NoteCanvas).evaluate().isNotEmpty,
      'open received page before suspension',
    );
    _parkedEditor = _activeCanvas.editor;
    return readResumePage('before-suspension');
  }

  Future<Map<String, Object?>> readResumePage(String name) async {
    await frame();
    final editor = _activeCanvas.editor;
    if (!identical(editor, _parkedEditor)) {
      throw StateError('The foreground editor was replaced');
    }
    return {
      'noteId': editor.notebook.id,
      'title': editor.notebook.title,
      'pageId': editor.page.id,
      'ink': [
        for (final obj in editor.page.objects)
          if (obj.type == ObjectType.ink) obj.id,
      ],
      'text': editor.page.objects.singleWhere((obj) => obj.id == 'text').text,
      'assetId': editor.page.objects
          .singleWhere((obj) => obj.id == 'image')
          .assetId,
      'capture': await capture(name),
    };
  }

  Future<Map<String, Object?>> continueResumePage() async {
    final canvas = find.byKey(const ValueKey('note-canvas'));
    await driver.dragFrom(
      driver.getCenter(canvas) - const Offset(90, 0),
      const Offset(160, 70),
      kind: ui.PointerDeviceKind.stylus,
    );
    final result = await readResumePage('after-writing');
    await leaveEditor();
    _parkedEditor = null;
    return result;
  }

  Future<String> capture(String name) async {
    await frame();
    final render =
        boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final rendered = await render.toImage(pixelRatio: 1);
    try {
      final bytes = (await rendered.toByteData(
        format: ui.ImageByteFormat.png,
      ))!;
      final file = File('${output.path}/$name.jpg');
      await file.writeAsBytes(
        image.encodeJpg(
          image.decodePng(bytes.buffer.asUint8List())!,
          quality: 92,
        ),
      );
      return file.path;
    } finally {
      rendered.dispose();
    }
  }
}
