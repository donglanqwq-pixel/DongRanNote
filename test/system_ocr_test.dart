import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/platform/system_ocr.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('system-ocr-fixture');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));
  Map<String, Object> result() => {
    'width': 100,
    'height': 80,
    'language': 'zh-Hans-CN',
    'lines': [
      {
        'text': '系统 OCR',
        'words': [
          {
            'text': '系统',
            'bounds': [-2, 10, 32, 20],
          },
          {
            'text': 'OCR',
            'bounds': [40, 10, 50, 20],
          },
        ],
      },
    ],
  };

  test(
    'missing system API is unavailable without an embedded fallback',
    () async {
      final ocr = SystemOcr(channel: channel);
      expect((await ocr.capabilities()).available, isFalse);
      expect(await ocr.recognize(Uint8List.fromList([1])), isNull);
    },
  );
  test(
    'system capabilities and pixel words preserve recognized text',
    () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'capabilities') {
          return {
            'available': true,
            'languages': ['en-US', 'zh-Hans-CN'],
            'maxImageDimension': 2600,
          };
        }
        expect(call.arguments['language'], 'zh-Hans-CN');
        expect(call.arguments['bytes'], [1, 2, 3]);
        return result();
      });
      final ocr = SystemOcr(channel: channel);
      expect((await ocr.capabilities()).languages, ['en-US', 'zh-Hans-CN']);
      final recognized = (await ocr.recognize(
        Uint8List.fromList([1, 2, 3]),
        language: 'zh-Hans-CN',
      ))!;
      expect(recognized.text, '系统 OCR');
      expect(recognized.size, const Size(100, 80));
      expect(
        recognized.lines.single.words.first.bounds,
        const Rect.fromLTWH(0, 10, 30, 20),
      );
    },
  );
  test('invalid coordinates and empty input are rejected', () async {
    final malformed = result();
    malformed['width'] = double.nan;
    expect(() => SystemOcrResult.fromMap(malformed), throwsFormatException);
    expect(
      SystemOcr(channel: channel).recognize(Uint8List(0)),
      throwsFormatException,
    );
  });
  test(
    'all instances serialize calls and continue after a system failure',
    () async {
      final gate = Completer<void>();
      var calls = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls++;
        if (calls == 1) {
          await gate.future;
          throw PlatformException(code: 'ocr_failed');
        }
        return result();
      });
      final first = SystemOcr(channel: channel)
          .recognize(Uint8List.fromList([1]));
      final failed = expectLater(first, throwsA(isA<PlatformException>()));
      final second = SystemOcr(channel: channel)
          .recognize(Uint8List.fromList([2]));
      await Future<void>.delayed(Duration.zero);
      expect(calls, 1);
      gate.complete();
      await failed;
      expect((await second)!.text, '系统 OCR');
      expect(calls, 2);
    },
  );
}
