import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/platform/native_dialogs.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  for (final answer in ['  课堂资料  ', null, '   ']) {
    testWidgets('iOS new folder uses native text result: $answer', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1180, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final original = await repo.createNotebook('保留的笔记');
      var calls = 0;
      messenger.setMockMethodCallHandler(NativeDialogs.channel, (call) async {
        expect(call.method, 'show');
        expect(call.arguments['kind'], 'text');
        expect(call.arguments['title'], '新建文件夹');
        expect(call.arguments['hint'], '文件夹名称');
        calls++;
        return answer;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(NativeDialogs.channel, null),
      );
      await tester.pumpWidget(NotesApp(repository: repo));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('新建文件夹'));
      await tester.pumpAndSettle();
      expect(calls, 1);
      expect(find.byType(AlertDialog), findsNothing);
      expect(
        repo.folders.map((f) => f.name),
        answer == '  课堂资料  ' ? ['课堂资料'] : isEmpty,
      );
      expect(repo.notebook(original.id)!.title, '保留的笔记');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
  }

  testWidgets(
    'iOS folder storage failure preserves existing notes and reports error',
    (tester) async {
      tester.view.physicalSize = const Size(1180, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final store = MemoryKeyValueStore();
      final repo = await LibraryRepository.open(store: store);
      final original = await repo.createNotebook('保留的笔记');
      messenger.setMockMethodCallHandler(
        NativeDialogs.channel,
        (_) async => '课堂资料',
      );
      addTearDown(
        () => messenger.setMockMethodCallHandler(NativeDialogs.channel, null),
      );
      await tester.pumpWidget(NotesApp(repository: repo));
      await tester.pumpAndSettle();
      store.failNextCommit = true;
      await tester.tap(find.byTooltip('新建文件夹'));
      await tester.pumpAndSettle();
      expect(repo.folders, isEmpty);
      expect(repo.notebook(original.id)!.title, '保留的笔记');
      expect(find.textContaining('操作未完成'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await repo.close();
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );
}
