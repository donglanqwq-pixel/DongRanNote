// In-application UI driver for two real Windows Runner processes. This does not
// activate desktop windows or send input to other applications.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/platform/note_sync_controller.dart';

class NoteSyncWindowUi {
  NoteSyncWindowUi(this.binding, this.controller, this.output);
  final WidgetsBinding binding;
  final NoteSyncController controller;
  final Directory output;
  final boundary = GlobalKey();
  late final driver = LiveWidgetController(binding);

  Future<void> frame() => driver.pump(const Duration(milliseconds: 400));

  Future<void> waitFor(bool Function() condition, String label) async {
    final deadline = DateTime.now().add(const Duration(seconds: 30));
    while (!condition()) {
      if (DateTime.now().isAfter(deadline)) {
        throw StateError('$label: ${controller.failure}');
      }
      await driver.pump(const Duration(milliseconds: 50));
    }
    await frame();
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
    if (find.byTooltip('返回笔记库').evaluate().isEmpty) {
      await tap(find.byTooltip('更多工具'));
    }
    await tap(find.byTooltip('返回笔记库'));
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

