import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble.dart';
import 'package:lightweight_notes/core/scribble_repeat.dart';
import 'package:lightweight_notes/core/scribble_repeat_forest.dart';

import 'support/clipped_loop.dart';

Map<String, dynamic> model({double? constant}) => {
  'schema': 'scribble_body_repeat_forest_v1',
  'recognizer': 'unified_intent_v1',
  'feature_names': scribbleRepeatFeatureNames,
  'input_cast': 'float32',
  'imputation': List.filled(12, 0),
  'threshold': .6,
  'sensitivity_thresholds': {
    'conservative': .95,
    'standard': .6,
    'sensitive': .6,
  },
  'trees': [
    constant == null
        ? {
            'feature': [6, -2, -2],
            'threshold': [1, 0, 0],
            'left': [1, -1, -1],
            'right': [2, -1, -1],
            'probability': [0, .1, .9],
          }
        : {
            'feature': [-2],
            'threshold': [0],
            'left': [-1],
            'right': [-1],
            'probability': [constant],
          },
  ],
};

const line = [Offset(0, 0), Offset(10, 0), Offset(20, 2), Offset(30, 0)];
const sweep = [
  Offset(0, -4),
  Offset(10, -2),
  Offset(0, 0),
  Offset(10, 2),
  Offset(0, 4),
];

void main() {
  test(
    'shipping unified asset recognizes the existing clipped-loop regression',
    () {
      final recognizer = ScribbleEraseRecognizer.fromJson(
        File('assets/models/scribble_intent_v2.json').readAsStringSync(),
      );
      expect(recognizer.available, true);
      expect(recognizer.modelKind, 'unified_forest');
      final fixture = clippedLoopFixture();
      final result = recognizer.classify(
        fixture.sweep,
        repeatedBodyContext: () => [
          ScribbleRepeatPage(
            clip: const Rect.fromLTWH(0, 0, 400, 400),
            objects: [fixture.loop, fixture.anchor, fixture.protected],
          ),
        ],
      );
      expect(
        result.isErase,
        true,
        reason: '${result.reason} ${result.confidence}',
      );
    },
  );

  test('one model resolves intrinsic acceptance without a body query or legacy vote', () {
    final recognizer = ScribbleEraseRecognizer.fromJson(
      jsonEncode(model(constant: .9)),
    );
    expect(recognizer.available, true);
    expect(recognizer.modelKind, 'unified_forest');
    final result = recognizer.classify(
      line,
      hasOpposingInkContact: (_) => throw StateError('No legacy decision'),
      repeatedBodyContext: () => throw StateError('Unnecessary body query'),
    );
    expect(result.isErase, true);
    expect(result.reason, 'unified_intent');
    expect(
      recognizer.loadRepeatedBodyModel(jsonEncode(model(constant: 1))),
      false,
    );
    expect(recognizer.classify(line, hasInkTargets: false).isErase, false);
  });

  test('one model resolves rejection before consulting context', () {
    final recognizer = ScribbleEraseRecognizer.fromJson(
      jsonEncode(model(constant: .1)),
    );
    expect(
      recognizer
          .classify(
            sweep,
            hasOpposingInkContact: (_) => throw StateError('No legacy rescue'),
            repeatedBodyContext: () => throw StateError('Unnecessary context'),
          )
          .isErase,
      false,
    );
  });

  test(
    'uncertain intrinsic bounds require context; unknown is not an empty page',
    () {
      final recognizer = ScribbleEraseRecognizer.fromJson(jsonEncode(model()));
      expect(recognizer.classify(sweep).isErase, false);
      expect(recognizer.available, true);
      expect(
        recognizer.classify(sweep, repeatedBodyContext: () => const []).isErase,
        false,
      );
      expect(
        recognizer
            .classify(
              sweep,
              repeatedBodyContext: () => [
                ScribbleRepeatPage(
                  clip: const Rect.fromLTRB(-20, -20, 30, 30),
                  objects: [
                    NoteObject(
                      id: 'body',
                      type: ObjectType.ink,
                      width: 0,
                      height: 0,
                      points: [InkPoint(5, -10), InkPoint(5, 10)],
                    ),
                  ],
                ),
              ],
            )
            .isErase,
        true,
      );
      expect(
        recognizer
            .classify(
              sweep,
              repeatedBodyContext: () => throw StateError('Unavailable'),
            )
            .isErase,
        false,
      );
      expect(recognizer.available, true);
    },
  );

  test('sensitivity is ordered thresholds of the same model', () {
    final recognizer = ScribbleEraseRecognizer.fromJson(
      jsonEncode(model(constant: .9)),
    );
    expect(
      recognizer
          .classify(line, sensitivity: ScribbleSensitivity.standard)
          .isErase,
      true,
    );
    expect(
      recognizer
          .classify(line, sensitivity: ScribbleSensitivity.conservative)
          .isErase,
      false,
    );
    expect(
      recognizer
          .classify(line, sensitivity: ScribbleSensitivity.sensitive)
          .isErase,
      true,
    );
    final invalid = model(constant: .9);
    invalid['sensitivity_thresholds']['conservative'] = .1;
    expect(
      ScribbleEraseRecognizer.fromJson(jsonEncode(invalid)).available,
      false,
    );
    invalid.remove('sensitivity_thresholds');
    expect(
      ScribbleEraseRecognizer.fromJson(jsonEncode(invalid)).available,
      false,
    );
  });
}
