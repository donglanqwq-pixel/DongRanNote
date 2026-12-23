import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/platform/native_dialogs.dart';
import 'package:lightweight_notes/ui/common.dart';
import 'package:lightweight_notes/ui/note_dialog.dart';
import 'package:lightweight_notes/ui/note_menu.dart';

void iosWidgets(String name, WidgetTesterCallback callback) => testWidgets(
  name,
  callback,
  variant: TargetPlatformVariant.only(TargetPlatform.iOS),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() {
    messenger.setMockMethodCallHandler(NativeDialogs.channel, null);
  });
  Future<void> host(
    WidgetTester tester,
    void Function(BuildContext) run,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => run(context),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
  }

  iosWidgets('iOS confirmation passes labels and requires literal true', (
    tester,
  ) async {
    for (final answer in [true, false, null, 'true', 1]) {
      bool? result;
      messenger.setMockMethodCallHandler(NativeDialogs.channel, (call) async {
        expect(call.method, 'show');
        expect(call.arguments['title'], '标题');
        expect(call.arguments['body'], '正文');
        expect(call.arguments['action'], '继续');
        expect(call.arguments['cancel'], '取消');
        expect(call.arguments['destructive'], false);
        return answer;
      });
      await host(
        tester,
        (c) async => result = await confirmAction(c, '标题', '正文', action: '继续'),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(result, answer == true);
      expect(find.byType(NoteDialog), findsNothing);
    }
  });
  iosWidgets('destructive confirmation sends explicit native action intent', (
    tester,
  ) async {
    messenger.setMockMethodCallHandler(NativeDialogs.channel, (call) async {
      expect(call.arguments['destructive'], true);
      expect(call.arguments['action'], '删除');
      return true;
    });
    bool? result;
    await host(
      tester,
      (c) async => result = await confirmAction(
        c,
        '删除所选项目？',
        '此操作无法撤销。',
        action: '删除',
        destructive: true,
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(result, true);
    expect(find.byType(NoteDialog), findsNothing);
  });

  testWidgets(
    'Flutter destructive confirmation keeps red text on its own tint',
    (tester) async {
      await host(
        tester,
        (c) => confirmAction(
          c,
          '删除所选项目？',
          '此操作无法撤销。',
          action: '删除',
          destructive: true,
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      final button = tester.widget<FilledButton>(
        find.ancestor(of: find.text('删除'), matching: find.byType(FilledButton)),
      );
      final danger = noteDestructiveColorFor(
        tester.element(find.text('删除')),
      );
      expect(button.style!.foregroundColor!.resolve({}), danger);
      expect(
        button.style!.backgroundColor!.resolve({}),
        danger.withValues(alpha: .14),
      );
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
    },
  );
  iosWidgets('native text trims result, blank or cancel never saves', (
    tester,
  ) async {
    for (final answer in [' 新名称 ', '  ', null, true]) {
      String? result = 'unchanged';
      messenger.setMockMethodCallHandler(NativeDialogs.channel, (call) async {
        expect(call.arguments['kind'], 'text');
        expect(call.arguments['value'], '旧名称');
        expect(call.arguments['hint'], '名称');
        return answer;
      });
      await host(
        tester,
        (c) async =>
            result = await requestText(c, '重命名', value: '旧名称', hint: '名称'),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(result, answer == ' 新名称 ' ? '新名称' : null);
      expect(find.byType(NoteDialog), findsNothing);
    }
  });
  for (final code in ['busy', 'invalid_arguments', 'interrupted']) {
    iosWidgets('native $code fails closed without duplicate UI', (
      tester,
    ) async {
      bool? result;
      messenger.setMockMethodCallHandler(
        NativeDialogs.channel,
        (_) async => throw PlatformException(code: code),
      );
      await host(
        tester,
        (c) async => result = await confirmAction(c, '确认', '正文'),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(result, false);
      expect(find.byType(NoteDialog), findsNothing);
    });
  }
  for (final missing in [true, false]) {
    iosWidgets('unavailable native bridge falls back safely $missing', (
      tester,
    ) async {
      bool? result;
      messenger.setMockMethodCallHandler(NativeDialogs.channel, (_) async {
        if (missing) throw MissingPluginException();
        throw PlatformException(code: 'unavailable');
      });
      await host(
        tester,
        (c) async => result = await confirmAction(c, '确认', '正文'),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.byType(NoteDialog), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(result, false);
    });
  }
  testWidgets('non-iOS skips the native channel', (tester) async {
    messenger.setMockMethodCallHandler(
      NativeDialogs.channel,
      (_) async => fail('must not call native'),
    );
    await host(tester, (c) => confirmAction(c, '确认', '正文'));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byType(NoteDialog), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
  });
  iosWidgets('multiline remains Flutter and supports cancel', (tester) async {
    String? result = 'unchanged';
    messenger.setMockMethodCallHandler(
      NativeDialogs.channel,
      (_) async => fail('must not call native'),
    );
    await host(
      tester,
      (c) async => result = await requestText(c, '文本', multiline: true),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).maxLines, 12);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 500));
    expect(result, null);
  });
  for (final text in [false, true]) {
    iosWidgets(
      'covered but mounted caller discards late native result text=$text',
      (tester) async {
        final reply = Completer<Object?>();
        Object? result = 'waiting';
        late BuildContext caller;
        messenger.setMockMethodCallHandler(
          NativeDialogs.channel,
          (_) => reply.future,
        );
        await host(tester, (c) async {
          caller = c;
          result = text
              ? await requestText(c, '名称')
              : await confirmAction(c, '确认', '正文');
        });
        await tester.tap(find.text('open'));
        await tester.pump();
        Navigator.of(caller).push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('cover')),
          ),
        );
        await tester.pumpAndSettle();
        expect(caller.mounted, isTrue);
        reply.complete(text ? 'late-name' : true);
        await tester.pumpAndSettle();
        expect(result, text ? null : false);
        expect(find.text('cover'), findsOneWidget);
        expect(find.byType(NoteDialog), findsNothing);
      },
    );
  }
  iosWidgets('disposed caller ignores a late native acceptance', (
    tester,
  ) async {
    final reply = Completer<bool>();
    bool? result;
    messenger.setMockMethodCallHandler(
      NativeDialogs.channel,
      (_) => reply.future,
    );
    await host(
      tester,
      (c) async => result = await confirmAction(c, '确认', '正文'),
    );
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
    reply.complete(true);
    await tester.pumpAndSettle();
    expect(result, false);
    expect(tester.takeException(), isNull);
  });
}
