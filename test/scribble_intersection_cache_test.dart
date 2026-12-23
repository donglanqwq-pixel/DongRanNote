import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble_eraser.dart';

NoteObject _line(String id, Offset a, Offset b) => createInkStroke(
  [InkPoint(a.dx, a.dy), InkPoint(b.dx, b.dy, time: 25)],
  const BrushPreset(kind: BrushKind.ballpoint, width: 3, smoothing: 0),
  id: id,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('cached overlap is specific to immutable stroke geometry', () {
    const hull = [
      Offset(20, 20),
      Offset(60, 20),
      Offset(60, 60),
      Offset(20, 60),
    ];
    final inner = _line('inner', const Offset(31, 42), const Offset(49, 42));
    final touching = _line(
      'same-id',
      const Offset(40, 3),
      const Offset(40, 43),
    );
    Map<String, Object> snapshot(List<NoteObject> objects) {
      final result = eraseScribbleInk(objects, hull);
      return {
        'aborted': result.aborted,
        'changed': result.changed,
        'affected': result.affectedStrokes,
        'candidateCount': result.candidateCount,
        'objects': [for (final o in result.objects) o.toJson()..remove('id')],
      };
    }

    final before = [inner, touching];
    final expected = snapshot(before);
    expect(snapshot(before), expected);

    // Same IDs and still near the hull, but the renderer's overlap changed.
    final shifted = touching.copyWith(
      position: touching.position + const Offset(21, 0),
    );
    final edited = [inner, shifted];
    final coldEdited = snapshot([for (final o in edited) o.copyWith()]);
    expect(coldEdited, isNot(expected));
    expect(snapshot(edited), coldEdited);
    expect(snapshot(edited), coldEdited);
    expect(snapshot(before), expected);
  });

  test('a stroke in an empty outline corner stays disconnected', () {
    final surrounding = createInkStroke(
      const [InkPoint(0, 0), InkPoint(100, 0), InkPoint(100, 100)],
      const BrushPreset(kind: BrushKind.ballpoint, width: 3, smoothing: 0),
      id: 'surrounding',
    );
    final target = _line('target', const Offset(10, 80), const Offset(20, 80));
    const hull = [
      Offset(5, 75), Offset(25, 75), Offset(25, 85), Offset(5, 85),
    ];
    // The coarse piece's box encloses the target, but none of the actual nibs
    // or connecting edges do. Neither cold nor cached queries may join them.
    for (var repeat = 0; repeat < 2; repeat++) {
      final result = eraseScribbleInk([surrounding, target], hull);
      expect(result.aborted, false);
      expect(result.objects, [same(surrounding)]);
      expect(result.affectedStrokes, 1);
    }
  });
}
