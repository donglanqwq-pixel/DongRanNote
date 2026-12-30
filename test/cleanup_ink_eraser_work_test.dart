import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';

class CountingMarker extends NoteObject {
  CountingMarker()
    : super(
        id: 'marker',
        type: ObjectType.ink,
        width: 100,
        height: .01,
        brush: BrushKind.highlighter,
        strokeWidth: 12,
        inkVersion: currentInkVersion,
        smoothing: 0,
        points: const [InkPoint(0, 0), InkPoint(100, 0, time: 100)],
      );

  int typeReads = 0;
  @override
  ObjectType get type {
    typeReads++;
    return super.type;
  }

  int brushReads = 0;

  @override
  BrushPreset get brushPreset {
    brushReads++;
    return super.brushPreset;
  }
}

List<Map<String, dynamic>> canonical(List<NoteObject> objects) => [
  for (final object in objects) object.toJson()..remove('id'),
];

void main() {
  test(
    'empty sweeps stay out of the object list; later contact still erases',
    () {
      final marker = CountingMarker();
      final editor = EditorController(
        Notebook(
          id: 'empty',
          title: '',
          pages: [
            NotePage(id: 'p', objects: [marker]),
          ],
        ),
      );
      addTearDown(editor.dispose);
      editor.beginTransaction();
      marker.typeReads = 0;
      expect(
        editor.eraseAcrossPages({
          0: [
            const [Offset(300, 300)],
          ],
        }),
        isFalse,
      );
      expect(marker.typeReads, 0);
      expect(
        editor.eraseAcrossPages({
          0: [
            const [Offset(50, 1)],
          ],
        }, wholeStroke: true),
        isTrue,
      );
      editor.commitTransaction();
      expect(editor.page.objects, isEmpty);
      expect(editor.undoCount, 1);
      editor.undo();
      expect(editor.page.objects.single, same(marker));
    },
  );

  test(
    'repeated eraser sweeps reuse the same rectangular edge preparation',
    () {
      for (final whole in [false, true]) {
        final short = CountingMarker();
        final dense = CountingMarker();
        final a = eraseInkObjects(
          [short],
          const [Offset(50, -20), Offset(50, 20)],
          radius: 1,
          wholeStroke: whole,
        );
        final b = eraseInkObjects(
          [dense],
          [for (var i = 0; i < 100; i++) Offset(50, i.isEven ? -20 : 20)],
          radius: 1,
          wholeStroke: whole,
        );
        expect(a.changed, isTrue);
        expect(b.affectedStrokes, a.affectedStrokes);
        expect(canonical(b.objects), canonical(a.objects));
        expect(dense.brushReads, short.brushReads);
        expect(dense.brushReads, lessThan(20));
        // Clipping never modifies the input retained by cancellation/undo.
        expect(dense.points, const [
          InkPoint(0, 0),
          InkPoint(100, 0, time: 100),
        ]);
      }
    },
  );

  test('whole-stroke misses retain the input list and hardware samples', () {
    final marker = CountingMarker();
    final objects = [marker];
    final before = marker.toJson();
    final result = eraseInkObjects(
      objects,
      const [Offset(50, 6.2), Offset(51, 6.2)],
      radius: .01,
      wholeStroke: true,
    );
    expect(result.changed, isFalse);
    expect(identical(result.objects, objects), isTrue);
    expect(marker.toJson(), before);
  });

  test('dense rectangular clipping cancels, undoes and redoes atomically', () {
    final marker = CountingMarker();
    final notebook = Notebook(
      id: 'book',
      title: '',
      pages: [
        NotePage(id: 'page', objects: [marker]),
      ],
    );
    final editor = EditorController(notebook);
    addTearDown(editor.dispose);
    final path = [
      for (var i = 0; i < 100; i++) Offset(50, i.isEven ? -20 : 20),
    ];
    editor.beginTransaction();
    expect(editor.erase(path, radius: 1), isTrue);
    expect(editor.page.objects, hasLength(2));
    editor.cancelTransaction();
    expect(editor.notebook.toJson(), notebook.toJson());
    editor.beginTransaction();
    expect(editor.erase(path, radius: 1), isTrue);
    editor.commitTransaction();
    final clipped = editor.notebook.toJson();
    expect(editor.undoCount, 1);
    editor.undo();
    expect(editor.notebook.toJson(), notebook.toJson());
    editor.redo();
    expect(editor.notebook.toJson(), clipped);
  });
}
