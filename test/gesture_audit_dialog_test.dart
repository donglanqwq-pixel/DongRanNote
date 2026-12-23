import 'support/font_fixtures.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/gesture_audit.dart';
import 'package:lightweight_notes/core/viewport.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/gesture_audit_dialog.dart';
import 'package:lightweight_notes/ui/app_theme.dart';

class _Picker extends FilePicker {
  Uint8List? captured;
  String? result;
  bool fail = false;
  @override
  Future<String?> saveFile({
    String? dialogTitle,
    String? fileName,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Uint8List? bytes,
    bool lockParentWindow = false,
  }) async {
    captured = bytes;
    if (fail) throw StateError('save failed');
    return result;
  }
}

void main() {
  testWidgets(
    'local capture controls, cancelled/failed export and disabled persistence',
    (tester) async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final a = GestureAudit();
      final picker = _Picker();
      FilePicker.platform = picker;
      a.start(
        1,
        trackpad: false,
        size: const Size(320, 600),
        pixelRatio: 2,
        viewport: const ViewportSnapshot(Offset.zero, 1, 0),
        contacts: {},
        objectCount: 0,
        pageCount: 1,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () =>
                    showGestureAuditDialog(context, repo, recorder: a),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.textContaining('不上传'), findsOneWidget);
      await tester.tap(find.text('导出 JSON'));
      await tester.pumpAndSettle();
      expect(
        jsonDecode(utf8.decode(picker.captured!))['schema'],
        'dongran.gesture-audit.v1',
      );
      expect(find.text('调试数据已导出。'), findsNothing);
      picker.fail = true;
      await tester.tap(find.text('导出 JSON'));
      await tester.pumpAndSettle();
      expect(find.text('导出失败，请重试。'), findsOneWidget);
      await tester.tap(find.byType(SwitchListTile));
      await tester.pumpAndSettle();
      expect(a.enabled, isFalse);
      expect(a.count, 0);
      expect(repo.settings['gestureAuditEnabled'], isFalse);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isFalse,
      );
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    },
  );

  testWidgets(
    'narrow dark and light large text diagnostic UI remains scrollable',
    (tester) async {
      await tester.runAsync(() async {
        await (FontLoader('NotoSansSC')
              ..addFont(loadFontFixture('assets/fonts/NotoSansSC-Regular.ttf')))
            .load();
      });
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      for (final brightness in Brightness.values) {
        final capture = GlobalKey();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildNoteTheme(brightness),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(1.6)),
              child: RepaintBoundary(key: capture, child: child),
            ),
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => showGestureAuditDialog(
                    context,
                    repo,
                    recorder: GestureAudit(),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        expect(find.text('关闭').hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.runAsync(() async {
          final boundary =
              capture.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final image = await boundary.toImage();
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          final file = File(
            'artifacts/reports/verification/donglan/audit-${brightness.name}-1.6.png',
          );
          await file.parent.create(recursive: true);
          await file.writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
        await tester.drag(
          find.byType(SingleChildScrollView).first,
          const Offset(0, -700),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('请谨慎分享').hitTestable(), findsOneWidget);
        expect(find.text('关闭').hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.runAsync(() async {
          final boundary =
              capture.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final image = await boundary.toImage();
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          await File(
            'artifacts/reports/verification/donglan/audit-${brightness.name}-bottom-1.6.png',
          ).writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
        await tester.tap(find.text('关闭'));
        await tester.pumpAndSettle();
      }
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    },
  );
}
