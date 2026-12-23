import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/platform/clipboard_write_native.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('lightweight_notes/files');
  tearDown(
    () =>
        binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null),
  );

  test('late image rendering cannot overwrite a newer text copy', () async {
    final writes = <String>[];
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      writes.add((call.arguments as Map)['token'] as String);
      return 'published';
    });
    final image = Completer<Uint8List>();
    final older = publishClipboardSelection(
      token: 'older',
      renderPng: () => image.future,
    );
    await publishClipboardSelection(token: 'newest', text: 'new text');
    image.complete(Uint8List.fromList([1]));
    await older;
    expect(writes, ['newest']);
    expect(publishedClipboardRevision('newest'), 'published');
    expect(publishedClipboardRevision('older'), isNull);
  });

  test(
    'late channel response cannot overwrite newer publication metadata',
    () async {
      final first = Completer<String>();
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        return (call.arguments as Map)['token'] == 'pending'
            ? first.future
            : 'newer-revision';
      });
      final pending = publishClipboardSelection(token: 'pending', text: 'old');
      await Future<void>.delayed(Duration.zero);
      await publishClipboardSelection(token: 'newer', text: 'new');
      first.complete('older-revision');
      await pending;
      expect(publishedClipboardRevision('newer'), 'newer-revision');
      expect(publishedClipboardRevision('pending'), isNull);
    },
  );
}
