import 'dart:convert';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/scribble_eraser.dart';
import 'package:lightweight_notes/core/scribble_repeat.dart';

import 'support/pass_envelope.dart';

void main() {
  test(
    'pass envelope expansion preserves the notch formula and complete targets',
    () {
      final f = passEnvelopeFixture();
      final original = [...f.targets, ...f.neighbors];
      final snapshot = jsonEncode([for (final o in original) o.toJson()]);
      final model = acceptedPassEnvelopeIntent();
      final decision = model.classify(
        f.path,
        repeatedBodyContext: () => [
          ScribbleRepeatPage(
            clip: const Rect.fromLTWH(0, 0, 400, 400),
            objects: original,
          ),
        ],
      );
      expect(decision.isErase, true, reason: decision.reason);
      for (final source in [original, original.reversed.toList()]) {
        final result = eraseScribbleInk(source, f.path);
        expect(result.aborted, false);
        expect(result.affectedStrokes, f.targets.length);
        expect(
          result.objects,
          source.where((o) => f.neighbors.contains(o)).toList(),
        );
      }
      expect(jsonEncode([for (final o in original) o.toJson()]), snapshot);
    },
  );
}
