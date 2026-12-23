import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/platform/native_files.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/clipboard-content');
  late NativeFiles files;
  setUp(() => files = NativeFiles(channel: channel));
  tearDown(() async {
    await files.dispose();
    debugDefaultTargetPlatformOverride = null;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      null,
    );
  });

  test('typed content validates images, strings and optional empty fields', () {
    expect(ClipboardContent.fromMap({}).isEmpty, isTrue);
    expect(ClipboardContent.fromMap({'text': ''}).isEmpty, isTrue);
    expect(ClipboardContent.fromMap({'ownerToken': 'local'}).isEmpty, isFalse);
    final content = ClipboardContent.fromMap({
      'image': {
        'name': '../image.png',
        'data': Uint8List.fromList([1, 2]),
      },
      'text': 'hello',
      'revision': 'ios:3',
      'ownerToken': 'local',
    });
    expect(content.image!.name, 'image.png');
    expect(content.text, 'hello');
    expect(content.revision, 'ios:3');
    expect(content.ownerToken, 'local');
    for (final invalid in <Map<String, dynamic>>[
      {'image': 'bad'},
      {
        'image': {'data': Uint8List(0)},
      },
      {
        'image': {'data': Uint8List(64 * 1024 * 1024 + 1)},
      },
      {'text': 5},
      {'text': 'x' * 100001},
      {'revision': 'x' * 257},
      {'ownerToken': 'x' * 129},
    ]) {
      expect(() => ClipboardContent.fromMap(invalid), throwsFormatException);
    }
    expect(
      ClipboardContent.fromMap({'text': 'x' * 100000}).text!.length,
      100000,
    );
  });

  test(
    'startup does not read clipboard and snapshot uses one platform call',
    () async {
      final calls = <String>[];
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        calls.add(call.method);
        return switch (call.method) {
          'getPendingFiles' => [],
          'clipboardRevision' => 'android:42:1',
          'clipboardContent' => {
            'text': 'latest',
            'revision': 'android:42:1',
            'image': {
              'name': 'image.png',
              'data': Uint8List.fromList([1]),
            },
          },
          _ => null,
        };
      });
      await files.initialize();
      expect(calls, ['getPendingFiles']);
      expect(await files.clipboardRevision(), 'android:42:1');
      final content = await files.readClipboard(
        internalToken: 'ignored-on-native',
      );
      expect(content.text, 'latest');
      expect(content.image, isNotNull);
      expect(calls, [
        'getPendingFiles',
        'clipboardRevision',
        'clipboardContent',
      ]);
    },
  );

  test('null, empty and text snapshots retain their meaning', () async {
    dynamic value;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (_) async => value,
    );
    expect((await files.readClipboard()).isEmpty, isTrue);
    value = <String, dynamic>{};
    expect((await files.readClipboard()).isEmpty, isTrue);
    value = {'text': 'text'};
    expect((await files.readClipboard()).text, 'text');
    value = {'text': 1};
    await expectLater(files.readClipboard(), throwsFormatException);
    value = 42;
    await expectLater(files.clipboardRevision(), throwsFormatException);
  });

  test('permission and changed-generation failures remain visible', () async {
    for (final code in ['clipboard_permission', 'clipboard_changed']) {
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        _,
      ) async {
        throw PlatformException(code: code, message: code);
      });
      await expectLater(
        files.readClipboard(),
        throwsA(
          isA<ClipboardImageException>()
              .having((e) => e.message, 'message', code)
              .having(
                (e) => e is ClipboardUnavailableException,
                'unsupported',
                isFalse,
              ),
        ),
      );
      await expectLater(
        files.clipboardRevision(),
        throwsA(isA<ClipboardImageException>()),
      );
    }
  });

  test(
    'missing desktop bridge reads only explicit text and keeps failures',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      var reads = 0;
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          expect(call.method, 'Clipboard.getData');
          reads++;
          return {'text': 'desktop'};
        },
      );
      expect(await files.clipboardRevision(), isNull);
      expect(reads, 0);
      expect((await files.readClipboard()).text, 'desktop');
      expect(reads, 1);
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (_) async {
          throw PlatformException(code: 'denied', message: 'denied');
        },
      );
      await expectLater(
        files.readClipboard(),
        throwsA(isA<ClipboardImageException>()),
      );
    },
  );

  test('missing mobile bridge reports unsupported instead of empty', () async {
    for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
      debugDefaultTargetPlatformOverride = platform;
      await expectLater(
        files.readClipboard(),
        throwsA(isA<ClipboardUnavailableException>()),
      );
    }
  });

  for (final method in [
    'clipboardContent',
    'clipboardRevision',
    'clipboardImage',
  ]) {
    test('in-flight $method cannot deliver content after dispose', () async {
      final entered = Completer<void>();
      final response = Completer<dynamic>();
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        expect(call.method, method);
        entered.complete();
        return response.future;
      });
      final Future<dynamic> pending = switch (method) {
        'clipboardContent' => files.readClipboard(),
        'clipboardRevision' => files.clipboardRevision(),
        _ => files.pasteImage(),
      };
      await entered.future;
      await files.dispose();
      final rejected = expectLater(pending, throwsStateError);
      response.complete(switch (method) {
        'clipboardContent' => {'text': 'stale'},
        'clipboardRevision' => 'ios:9',
        _ => {
          'name': 'stale.png',
          'data': Uint8List.fromList([1]),
        },
      });
      await rejected;
    });
  }

  test(
    'disposed snapshot, revision and existing image entry reject access',
    () async {
      await files.dispose();
      await expectLater(files.clipboardRevision(), throwsStateError);
      await expectLater(files.readClipboard(), throwsStateError);
      await expectLater(files.pasteImage(), throwsStateError);
    },
  );
}
