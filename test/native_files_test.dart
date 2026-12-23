import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/platform/native_files.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/lightweight_notes/files');
  late NativeFiles files;
  setUp(() {
    files = NativeFiles(channel: channel);
  });
  tearDown(() async {
    await files.dispose();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
  });

  Future<void> send(String method, [Object? arguments]) async {
    final complete = Completer<void>();
    await binding.defaultBinaryMessenger.handlePlatformMessage(
      channel.name,
      const StandardMethodCodec().encodeMethodCall(
        MethodCall(method, arguments),
      ),
      (_) => complete.complete(),
    );
    await complete.future;
  }

  test('startup pending files are not lost before the UI subscribes', () async {
    var drains = 0;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method == 'getPendingFiles') {
        drains++;
        return [
          {
            'name': '../notes.pdf',
            'data': Uint8List.fromList([1, 2, 3]),
          },
        ];
      }
      return null;
    });
    await files.initialize();
    final file = await files.incoming.first;
    expect(file.name, 'notes.pdf');
    expect(file.bytes, [1, 2, 3]);
    expect(drains, 1);
    await files.initialize();
    expect(drains, 1);
  });

  test(
    'native file notifications drain and import errors stay visible',
    () async {
      final queued = <Map<String, Object>>[];
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        if (call.method == 'getPendingFiles') {
          final copy = List.of(queued);
          queued.clear();
          return copy;
        }
        return null;
      });
      await files.initialize();
      final received = files.incoming.first;
      queued.add({
        'name': '共享笔记.dlnote',
        'data': Uint8List.fromList([4, 5]),
      });
      await send('incomingFiles');
      expect((await received).name, '共享笔记.dlnote');
      final error = files.errors.first;
      await send('incomingFileError', '文件超过大小限制');
      expect(await error, '文件超过大小限制');
    },
  );

  test('missing native clipboard reports unsupported rather than pretending success', () async {
    await files.initialize();
    expect(files.nativeAvailable, false);
    await expectLater(
      files.pasteImage(),
      throwsA(isA<ClipboardImageException>()),
    );
  });

  test(
    'clipboard handles empty, valid and malformed data distinctly',
    () async {
      dynamic result;
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (call) async => result,
      );
      expect(await files.pasteImage(), isNull);
      result = {
        'name': 'paste.png',
        'data': Uint8List.fromList([1, 2, 3]),
      };
      expect((await files.pasteImage())!.name, 'paste.png');
      result = {'name': 'bad.png', 'data': Uint8List(0)};
      await expectLater(files.pasteImage(), throwsFormatException);
    },
  );

  test(
    'native permission error is translated to a user-readable message',
    () async {
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        throw PlatformException(code: 'denied', message: '系统未允许粘贴');
      });
      await expectLater(
        files.pasteImage(),
        throwsA(
          predicate(
            (error) =>
                error is ClipboardImageException && error.message == '系统未允许粘贴',
          ),
        ),
      );
    },
  );
}
