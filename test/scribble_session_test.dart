import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/scribble.dart';
import 'package:lightweight_notes/core/scribble_repeat.dart';

void main() {
  test('intent sessions share only the parsed forest', () {
    final template = ScribbleRepeatIntent.fromJson(
      File('assets/models/body_repeat_v1.json').readAsStringSync(),
      resolveIntrinsic: true,
    );
    final first = template.newSession();
    final second = template.newSession();
    expect(first, isNot(same(second)));
    expect(first.forest, same(template.forest));
    expect(second.forest, same(template.forest));
    expect(first.resolveIntrinsic, isTrue);
    expect(second.resolveIntrinsic, isTrue);
  });

  test('unified sessions retain the same decisions in each sensitivity', () {
    final template = ScribbleEraseRecognizer.fromJson(
      File('assets/models/scribble_intent_v2.json').readAsStringSync(),
    );
    final first = template.newSession();
    final second = template.newSession();
    final path = [
      for (var i = 0; i < 20; i++) Offset(i.isEven ? 0 : 100, i * 2.0),
    ];
    expect(first.available, isTrue);
    expect(first, isNot(same(second)));
    for (final mode in ScribbleSensitivity.values) {
      final expected = template.classify(path, sensitivity: mode);
      for (final session in [first, second]) {
        final result = session.classify(path, sensitivity: mode);
        expect(result.isErase, expected.isErase);
        expect(result.reason, expected.reason);
        expect(result.confidence, expected.confidence);
      }
    }
  });

  test(
    'session add-on changes do not mutate the template or another session',
    () {
      final template = ScribbleEraseRecognizer.fromJson(
        File('assets/models/model_config.json').readAsStringSync(),
      );
      final first = template.newSession();
      final second = template.newSession();
      final repeat = File('assets/models/body_repeat_v1.json')
          .readAsStringSync();
      expect(first.loadRepeatedBodyModel(repeat), isTrue);
      expect(first.repeatedBodyAvailable, isTrue);
      expect(template.repeatedBodyAvailable, isFalse);
      expect(second.repeatedBodyAvailable, isFalse);
      final clone = first.newSession();
      expect(clone.repeatedBodyAvailable, isTrue);
      expect(first.loadRepeatedBodyModel(jsonEncode({})), isFalse);
      expect(first.repeatedBodyAvailable, isFalse);
      expect(clone.repeatedBodyAvailable, isTrue);
    },
  );

  test('disabled sessions keep their own failure reason', () {
    final template = ScribbleEraseRecognizer.disabled('test_failure');
    final first = template.newSession();
    first.disabledReason = 'changed_failure';
    expect(template.newSession().disabledReason, 'test_failure');
    expect(first.classify(const []).reason, 'changed_failure');
  });
}
