// Inference-only explanation export. Private observations are external inputs.
import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble.dart';
import 'package:lightweight_notes/core/scribble_repeat.dart';
import 'package:lightweight_notes/core/scribble_eraser.dart';

Map load(String path) => jsonDecode(utf8.decode(gzip.decode(File(path).readAsBytesSync()))) as Map;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('export actual frozen production decisions on selected real observations', () {
    const directory = 'ml_workspace/datasets/processed/external-continuation-20261120/actual-model-examples-v1';
    final output = File(const String.fromEnvironment('EXAMPLES_OUTPUT',
      defaultValue: '$directory/runtime-examples.json'));
    expect(output.existsSync(), false);
    final input = load(const String.fromEnvironment('EXAMPLES_INPUT',
      defaultValue: '$directory/selected-contexts.json.gz'));
    final native = load(const String.fromEnvironment('NATIVE_SCORE_INPUT',
      defaultValue: '$directory/native-scores.json.gz'));
    final scores = {for (final row in native['records']) row['id']: row};
    final asset = File('assets/models/scribble_intent_v2.json');
    final source = asset.readAsStringSync();
    final configuration = jsonDecode(source) as Map;
    final result = <Map<String, dynamic>>[];
    for (final example in input['examples']) {
      final recognizer = ScribbleEraseRecognizer.fromJson(source);
      expect(recognizer.available, true);
      final path = [for (final point in example['points']) Offset(point[0] * 1.0, point[1] * 1.0)];
      final objects = [for (final object in example['objects']) NoteObject.fromJson(Map<String, dynamic>.from(object))];
      var queriedContext = false;
      final decision = recognizer.classify(path,
        durationMs: (example['duration_ms'] as num).toDouble(),
        hasInkTargets: example['has_targets'],
        sensitivity: ScribbleSensitivity.standard,
        repeatedBodyContext: () {
          queriedContext = true;
          return [ScribbleRepeatPage(
            clip: Rect.fromLTWH(0, 0, example['width'] * 1.0, example['height'] * 1.0),
            objects: objects,
          )];
        });
      final score = scores[example['id']]!;
      expect(score['probability'], example['expected_probability']);
      expect(decision.isErase, score['probability'] > configuration['threshold']);
      bool? actualEdit;
      if (example['label'] == 0 && decision.isErase) {
        final edit = eraseScribbleInk(objects, path);
        expect(edit.aborted, false);
        actualEdit = edit.changed;
      }
      final body = <List<List<double>>>[];
      for (final object in objects) {
        if (object.type != ObjectType.ink || object.locked || object.opacity <= 0 || (object.color >> 24) == 0) continue;
        body.add([for (final point in object.points)
          [objectToPage(object, point.offset).dx, objectToPage(object, point.offset).dy]]);
      }
      result.add({
        for (final key in ['id', 'group', 'title', 'page', 'label', 'points', 'width', 'height']) key: example[key],
        'score': score['probability'], 'features': score['values'],
        'prediction': decision.isErase, 'reason': decision.reason,
        'runtime_returned_value': decision.confidence,
        'queried_context': queriedContext, 'actual_edit': actualEdit,
        'body': body, 'context_object_count': objects.length,
      });
      print('${example['id']}: full=${score['probability']} actual=${decision.isErase} context=$queriedContext edit=$actualEdit');
    }
    expect(asset.readAsStringSync(), source);
    output.writeAsStringSync(jsonEncode({
      'role': 'seen_data_explanation_not_independent_accuracy',
      'selection': input['selection'], 'model_asset': asset.path,
      'threshold': configuration['threshold'], 'feature_names': configuration['feature_names'],
      'examples': result,
    }));
  });
}
