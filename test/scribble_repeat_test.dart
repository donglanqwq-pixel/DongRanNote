import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble.dart';
import 'package:lightweight_notes/core/scribble_repeat.dart';
import 'package:lightweight_notes/core/scribble_repeat_forest.dart';

const gesture = [
  Offset(0, -2),
  Offset(4, 2),
  Offset(8, -2),
  Offset(12, 2),
  Offset(16, -2),
];
const intrinsic = <double>[3, 1.4, .2, .8, 1, .4];
const clip = Rect.fromLTWH(-100, -100, 200, 200);

Map<String, dynamic> forestJson({int column = 6, double threshold = 2.5}) => {
  'schema': 'scribble_body_repeat_forest_v1',
  'input_cast': 'float32',
  'feature_names': [...scribbleRepeatFeatureNames],
  'threshold': .5,
  'imputation': List.filled(12, 0),
  'trees': [
    {
      'feature': [column, -2, -2],
      'threshold': [threshold, -2, -2],
      'left': [1, -1, -1],
      'right': [2, -1, -1],
      'probability': [0, 0, 1],
    },
  ],
};
NoteObject body({Offset position = Offset.zero}) => NoteObject(
  id: 'same-id',
  type: ObjectType.ink,
  width: 0,
  height: 0,
  position: position,
  points: [const InkPoint(-2, 0), const InkPoint(20, 0)],
);
ScribbleRepeatPage page(
  NoteObject object, {
  Rect area = clip,
  Offset offset = Offset.zero,
}) => ScribbleRepeatPage(clip: area, objects: [object], offset: offset);

void main() {
  test('cached subtree bounds preserve known splits below unknown context', () {
    final json = forestJson();
    json['trees'] = [
      {
        // Context at root, intrinsic beneath it, context-only on the right.
        'feature': [6, 0, -2, -2, 7, -2, -2],
        'threshold': [1, 2, 0, 0, 1, 0, 0],
        'left': [1, 2, -1, -1, 5, -1, -1],
        'right': [4, 3, -1, -1, 6, -1, -1],
        'probability': [0, 0, .2, .8, 0, .3, .4],
      },
    ];
    final forest = ScribbleRepeatForest(json);
    for (final x in [1.0, 2.0, 3.0]) {
      final values = <double?>[x, 0, 0, 0, 0, 0];
      final bounds = forest.intrinsicBounds(values);
      final scores = [
        for (final a in [0.0, 2.0])
          for (final b in [0.0, 2.0])
            forest.probability([...values, a, b, 0, 0, 0, 0]),
      ]..sort();
      expect(bounds.lower, scores.first);
      expect(bounds.upper, scores.last);
    }
  });
  test('old hits, disabled base and trained logistic keep their original decision paths', () {
    final source = File('assets/models/model_config.json').readAsStringSync();
    final model = ScribbleEraseRecognizer.load(source);
    final dense = [
      for (var i = 0; i < 20; i++) Offset(i.isEven ? 0 : 100, i * 2.0),
    ];
    final before = model.classify(dense);
    expect(before.isErase, true);
    model.loadRepeatedBodyModel(jsonEncode(forestJson()));
    var calls = 0;
    final after = model.classify(
      dense,
      repeatedBodyContext: () {
        calls++;
        return [];
      },
    );
    expect(after.reason, before.reason);
    expect(after.confidence, before.confidence);
    expect(calls, 0);
    final logistic = jsonDecode(source) as Map<String, dynamic>;
    logistic.addAll({
      'kind': 'logistic',
      'weights': List.filled(7, 0),
      'means': List.filled(7, 0),
      'scales': List.filled(7, 1),
      'bias': -10,
      'threshold': .99,
    });
    final trained = ScribbleEraseRecognizer.load(jsonEncode(logistic));
    trained.loadRepeatedBodyModel(jsonEncode(forestJson()));
    expect(
      trained
          .classify(
            gesture,
            repeatedBodyContext: () {
              calls++;
              return [page(body())];
            },
          )
          .isErase,
      false,
    );
    expect(calls, 0);
    final disabled = ScribbleEraseRecognizer.disabled();
    disabled.loadRepeatedBodyModel(jsonEncode(forestJson()));
    expect(
      disabled
          .classify(gesture, repeatedBodyContext: () => [page(body())])
          .isErase,
      false,
    );
  });
  test('fixed asset validates exact feature order and tree shape', () {
    final source = File('assets/models/body_repeat_v1.json').readAsStringSync();
    final actual = ScribbleRepeatForest(jsonDecode(source));
    expect(actual.threshold, .35518818605386143);
    for (final mutate in <void Function(Map<String, dynamic>)>[
      (j) => j['feature_names'][0] = 'unknown',
      (j) => j['schema'] = 'other',
      (j) => j['input_cast'] = 'float64',
      (j) => j['trees'][0]['left'][0] = 0,
      (j) => j['trees'][0]['feature'][0] = 12,
      (j) => j['imputation'] = [0],
    ]) {
      final changed = forestJson();
      mutate(changed);
      expect(() => ScribbleRepeatForest(changed), throwsFormatException);
    }
  });
  test('intrinsic upper bound rejects without loading any page context', () {
    final intent = ScribbleRepeatIntent.fromJson(
      jsonEncode(forestJson(column: 0, threshold: 10)),
    );
    expect(
      intent.score(
        gesture,
        intrinsic,
        () => throw StateError('must stay lazy'),
      ),
      isNull,
    );
  });
  test(
    'real repeated crossings distinguish one repeated target from empty space',
    () {
      final intent = ScribbleRepeatIntent.fromJson(jsonEncode(forestJson()));
      final object = body();
      expect(intent.score(gesture, intrinsic, () => [page(object)]), 1);
      expect(intent.score(gesture, intrinsic, () => []), isNull);
      expect(
        intent.score(
          gesture,
          intrinsic,
          () => [page(object.copyWith(locked: true))],
        ),
        isNull,
      );
      expect(
        intent.score(
          gesture,
          intrinsic,
          () => [page(object.copyWith(color: 0x00243346))],
        ),
        isNull,
      );
    },
  );
  test('page offsets share the whole gesture frame; off-paper crossings do not count', () {
    final intent = ScribbleRepeatIntent.fromJson(jsonEncode(forestJson()));
    final object = body();
    const offset = Offset(321, 47);
    final shifted = gesture.map((p) => p + offset).toList();
    expect(
      intent.score(shifted, intrinsic, () => [page(object, offset: offset)]),
      1,
    );
    expect(intent.score(shifted, intrinsic, () => [page(object)]), isNull);
    expect(
      intent.score(
        gesture,
        intrinsic,
        () => [page(object, area: const Rect.fromLTRB(0, -10, 8, 10))],
      ),
      isNull,
    );
    expect(intent.score(gesture, intrinsic, () => [page(object)]), 1);
  });
  test('body projection preserves rotation, scaling and raw samples outside declared bounds', () {
    final intent = ScribbleRepeatIntent.fromJson(jsonEncode(forestJson()));
    final object = body().copyWith(rotation: .7, scaleX: 2, scaleY: 2);
    // A zero declared width/height deliberately cannot bound these raw samples.
    final transformed = gesture
        .map(
          (p) => Offset(
            (p.dx * .7648421872844885 - p.dy * .644217687237691) * 2,
            (p.dx * .644217687237691 + p.dy * .7648421872844885) * 2,
          ),
        )
        .toList();
    expect(intent.score(transformed, intrinsic, () => [page(object)]), 1);
  });
  test('immutable identity, offset changes and warm/cold work boundaries remain safe', () {
    final intent = ScribbleRepeatIntent.fromJson(jsonEncode(forestJson()));
    final object = body();
    expect(intent.score(gesture, intrinsic, () => [page(object)]), 1);
    expect(
      intent.score(
        gesture,
        intrinsic,
        () => [page(body(position: const Offset(50, 0)))],
      ),
      isNull,
    );
    int boundary(ScribbleRepeatIntent probe) {
      var lo = 0, hi = 1000000;
      while (lo < hi) {
        final mid = (lo + hi) ~/ 2;
        if (probe.score(
              gesture,
              intrinsic,
              () => [page(object)],
              maxWork: mid,
            ) ==
            null) {
          lo = mid + 1;
        } else {
          hi = mid;
        }
      }
      return lo;
    }

    final fresh = ScribbleRepeatIntent.fromJson(jsonEncode(forestJson()));
    final cold = boundary(fresh), warm = boundary(intent);
    expect(warm, cold);
    expect(
      intent.score(gesture, intrinsic, () => [page(object)], maxWork: cold - 1),
      isNull,
    );
    expect(
      intent.score(gesture, intrinsic, () => [page(object)], maxWork: cold),
      1,
    );
  });
  test('additive head preserves old entry point, sensitivity, and corrupt-asset behavior', () {
    final recognizer = ScribbleEraseRecognizer.fromJson(
      File('assets/models/model_config.json').readAsStringSync(),
    );
    final before = recognizer.classify(gesture);
    expect(before.isErase, false);
    expect(recognizer.loadRepeatedBodyModel(jsonEncode(forestJson())), true);
    final object = body();
    final selected = recognizer.classify(
      gesture,
      repeatedBodyContext: () => [page(object)],
    );
    expect(selected.reason, scribbleRepeatRoute);
    expect(selected.isErase, true);
    expect(recognizer.classify(gesture).isErase, before.isErase);
    expect(
      recognizer
          .classify(
            gesture,
            sensitivity: ScribbleSensitivity.conservative,
            repeatedBodyContext: () => throw StateError('must not run'),
          )
          .isErase,
      false,
    );
    expect(
      recognizer
          .classify(
            gesture,
            hasInkTargets: false,
            repeatedBodyContext: () => throw StateError('must not run'),
          )
          .isErase,
      false,
    );
    expect(
      recognizer
          .classify(
            gesture,
            repeatedBodyContext: () => throw StateError('unavailable page'),
          )
          .isErase,
      false,
    );
    expect(recognizer.available, true);
    expect(recognizer.loadRepeatedBodyModel('{bad'), false);
    expect(recognizer.available, true);
    expect(recognizer.classify(gesture).reason, before.reason);
  });
}
