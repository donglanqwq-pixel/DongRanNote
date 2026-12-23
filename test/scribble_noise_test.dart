import 'dart:io';
import 'dart:ui' show Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble.dart';
import 'package:lightweight_notes/core/scribble_contact.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('thin high-frequency underline noise cannot erase existing ink', () {
    final model = ScribbleEraseRecognizer.load(
      File('assets/models/model_config.json').readAsStringSync(),
    );
    final path = [
      for (var i = 0; i <= 320; i++)
        Offset(100 + 80 * i / 320, 100 + (i.isEven ? 0 : 1)),
    ];
    final dot = createInkStroke(
      [InkPoint(140, 100.5)],
      const BrushPreset(
        kind: BrushKind.ballpoint,
        width: 1,
        pressureEnabled: false,
        speedEnabled: false,
        tiltEnabled: false,
      ),
    );
    final result = model.classify(
      path,
      hasOpposingInkContact: (axis) => hasOpposingScribbleInkContact([
        ScribbleContactPage(
          clip: const Rect.fromLTWH(0, 0, 500, 500),
          fragments: [path],
          objects: [dot],
        ),
      ], axis),
    );
    expect(result.isErase, isFalse);
  });
}
