import 'dart:async';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/export_preferences.dart';
import 'package:lightweight_notes/data/export_service.dart';
import 'package:lightweight_notes/ui/editor_dialogs.dart';
import 'package:lightweight_notes/ui/file_delivery_actions.dart';
import 'package:material_ui/material_ui.dart';

class _Picker extends FilePicker {
  String? result;
  final filenames = <String?>[];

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
    filenames.add(fileName);
    return result;
  }
}

Notebook _note(String title) => Notebook(
  id: 'export-fixture',
  title: title,
  pages: [
    NotePage(
      id: 'one',
      background: PageBackground(kind: BackgroundKind.image),
    ),
    NotePage(id: 'blank'),
    NotePage(
      id: 'three',
      background: PageBackground(kind: BackgroundKind.image),
    ),
  ],
);

Future<void> _open(
  WidgetTester tester, {
  String title = '课堂.v1.2.png.zip',
  int? currentPage = 0,
  ExportPreferences preferences = const ExportPreferences(),
  required Future<PreparedNoteFile?> Function(ExportRequest) prepare,
}) async {
  tester.view.physicalSize = const Size(1000, 1100);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => showExportDialog(
              context,
              _note(title),
              currentPage,
              preferences: preferences,
              prepare: prepare,
            ),
            child: const Text('打开导出'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开导出'));
  await tester.pumpAndSettle();
}

Finder _field(String label) => find.byWidgetPredicate(
  (widget) => widget is TextField && widget.decoration?.labelText == label,
);

void main() {
  setUpAll(() => FilePicker.platform = _Picker());
  testWidgets('library export has no current page and restores whole note', (
    tester,
  ) async {
    ExportRequest? result;
    await _open(
      tester,
      currentPage: null,
      preferences: const ExportPreferences(range: 'current'),
      prepare: (request) async {
        result = request;
        return null;
      },
    );
    expect(find.text('整本（2 页内容）'), findsOneWidget);
    await tester.tap(find.byTooltip('导出范围'));
    await tester.pumpAndSettle();
    expect(find.textContaining('当前页'), findsNothing);
    await tester.tap(find.text('整本（2 页内容）').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存文件'));
    await tester.pumpAndSettle();
    expect(result!.range, 'all');
    expect(result!.options.pageIndices, isEmpty);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
  });

  testWidgets('invalid name and range stay by fields, focus and recover', (
    tester,
  ) async {
    final requests = <ExportRequest>[];
    await _open(
      tester,
      preferences: const ExportPreferences(range: 'range'),
      prepare: (request) async {
        requests.add(request);
        return null;
      },
    );
    await tester.enterText(_field('文件名称'), ' ');
    await tester.tap(find.text('保存文件'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(_field('文件名称')).decoration!.errorText,
      '请输入文件名。',
    );
    expect(
      tester.widget<TextField>(_field('文件名称')).focusNode!.hasFocus,
      isTrue,
    );
    expect(
      tester.widget<TextField>(_field('页码范围')).decoration!.errorText,
      '请输入页码。',
    );
    expect(requests, isEmpty);

    await tester.enterText(_field('文件名称'), '课堂.v1.2.PDF.pdf');
    await tester.enterText(_field('页码范围'), '4');
    await tester.tap(find.text('分享'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(_field('页码范围')).focusNode!.hasFocus,
      isTrue,
    );
    expect(
      tester.widget<TextField>(_field('页码范围')).decoration!.errorText,
      contains('1–3'),
    );

    await tester.enterText(_field('页码范围'), '3,1');
    await tester.tap(find.text('分享'));
    await tester.pumpAndSettle();
    expect(requests.single.filename, '课堂.v1.2');
    expect(requests.single.options.pageIndices, [2, 0]);
    expect(requests.single.share, isTrue);
    expect(
      tester.widget<TextField>(_field('页码范围')).decoration!.errorText,
      isNull,
    );
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
  });

  for (final format in [ExportFormat.png, ExportFormat.jpg]) {
    testWidgets('${format.name} shows actual ZIP count and single suffix', (
      tester,
    ) async {
      await _open(
        tester,
        preferences: ExportPreferences(options: ExportOptions(format: format)),
        prepare: (_) async => null,
      );
      expect(
        find.text('输出：课堂.v1.2.zip · 2 张 ${format.name.toUpperCase()}'),
        findsOneWidget,
      );
      await tester.tap(find.byTooltip('导出范围'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('当前页（1）').last);
      await tester.pumpAndSettle();
      expect(find.text('输出：课堂.v1.2.${format.name}'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
    });
  }

  testWidgets(
    'generation failure stays at actions and delayed retry saves once',
    (tester) async {
      final original = FilePicker.platform;
      final picker = _Picker();
      FilePicker.platform = picker;
      addTearDown(() => FilePicker.platform = original);
      var attempts = 0;
      final ready = Completer<PreparedNoteFile?>();
      await _open(
        tester,
        prepare: (_) {
          attempts++;
          if (attempts == 1) throw const FormatException('图片无法生成，请重试。');
          return ready.future;
        },
      );
      await tester.tap(find.text('保存文件'));
      await tester.pumpAndSettle();
      expect(find.text('图片无法生成，请重试。'), findsOneWidget);
      await tester.tap(find.text('保存文件'));
      await tester.pump();
      await tester.tap(find.text('保存文件'));
      await tester.pump();
      expect(attempts, 2);
      ready.complete(
        PreparedNoteFile(
          bytes: Uint8List.fromList([1]),
          filename: '课堂.pdf',
          mimeType: 'application/pdf',
        ),
      );
      await tester.pumpAndSettle();
      expect(picker.filenames, ['课堂.pdf']);
      expect(find.text('已保存'), findsNothing);
      expect(find.text('图片无法生成，请重试。'), findsNothing);
      picker.result = '课堂.pdf';
      await tester.tap(find.text('保存文件'));
      await tester.pumpAndSettle();
      expect(find.text('已保存'), findsOneWidget);
      expect(picker.filenames.length, 2);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
    },
  );
}
