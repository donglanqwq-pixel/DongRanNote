import 'dart:ui';
import 'dart:convert';

import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble.dart';
import 'package:lightweight_notes/core/scribble_repeat_forest.dart';

// Freeze the intent decision to isolate range, compositing and undo. This
// procedural scope fixture is not a training/accuracy observation.
ScribbleEraseRecognizer acceptedPassEnvelopeIntent() =>
    ScribbleEraseRecognizer.fromJson(
      jsonEncode({
        'schema': 'scribble_body_repeat_forest_v1',
        'recognizer': 'unified_intent_v1',
        'feature_names': scribbleRepeatFeatureNames,
        'input_cast': 'float32',
        'imputation': List.filled(12, 0),
        'threshold': .5,
        'sensitivity_thresholds': {
          'conservative': .5,
          'standard': .5,
          'sensitive': .5,
        },
        'trees': [
          {
            'feature': [-2],
            'threshold': [0],
            'left': [-1],
            'right': [-1],
            'probability': [1.0],
          },
        ],
      }),
    );

// Procedural two-expression scene. No notebook-derived samples.
({List<NoteObject> targets, List<NoteObject> neighbors, List<Offset> path})
passEnvelopeFixture() {
  const origin = Offset(40, 70);
  NoteObject body(String id, double x, double y, int color) => createInkStroke(
    [
      InkPoint(x + origin.dx, y + origin.dy, time: 0),
      InkPoint(x + origin.dx + 2, y + origin.dy + 10, time: 10),
      InkPoint(x + origin.dx + 12, y + origin.dy + 12, time: 20),
    ],
    BrushPreset(
      kind: BrushKind.ballpoint,
      width: 1.6,
      smoothing: 0,
      color: color,
    ),
    id: id,
  );
  return (
    targets: [
      for (final y in [20.0, 50.0, 80.0, 110.0])
        for (final x in [25.0, 55.0, 85.0, 115.0])
          body('target-$x-$y', x, y, 0xff4e89e4),
    ],
    neighbors: [
      body('neighbor-a', 173, 74, 0xffa274d1),
      body('neighbor-b', 192, 74, 0xffa274d1),
    ],
    path: [
      for (final p in const [
        Offset(0, 0),
        Offset(200, 0),
        Offset(0, 20),
        Offset(200, 40),
        Offset(0, 60),
        Offset(130, 80),
        Offset(0, 100),
        Offset(200, 120),
        Offset(0, 140),
      ])
        p + origin,
    ],
  );
}
