import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/ink_compaction.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/compact_notebook_ink.dart';
import 'package:lightweight_notes/data/library_repository.dart';

const brush = BrushPreset(width: 2, speedEnabled: false);
List<InkPoint> line([int count = 100]) => [
  for (var i = 0; i < count; i++) InkPoint(i * .5, 20, time: i * 4),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'one pass marker survives exchange and transforms; new points clear it',
    () {
      final original = createInkStroke(line(), brush);
      final compact = InkCompaction.compact(original);
      expect(compact.inkCompacted, isTrue);
      expect(identical(InkCompaction.compact(compact), compact), isTrue);
      final restored = NoteObject.fromJson(compact.toJson());
      expect(restored.inkCompacted, isTrue);
      expect(identical(InkCompaction.compact(restored), restored), isTrue);
      expect(compact.clone().inkCompacted, isTrue);
      expect(compact.copyWith(scaleX: 5, strokeWidth: 12).inkCompacted, isTrue);
      expect(compact.copyWith(points: compact.points).inkCompacted, isTrue);
      expect(
        compact.copyWith(points: [...compact.points]).inkCompacted,
        isFalse,
      );
    },
  );
  test('pathological strokes retain raw samples without tessellation', () {
    for (final count in [1024, 2048, 16384]) {
      final original = createInkStroke([
        for (var i = 0; i < count; i++)
          InkPoint(
            i.toDouble(),
            i < 64 ? 0 : (i.isEven ? 100000.0 : -100000.0),
            time: i * 4,
          ),
      ], brush);
      final watch = Stopwatch()..start();
      final compact = InkCompaction.compact(original);
      watch.stop();
      expect(identical(compact.points, original.points), isTrue);
      print('COMPACTION_BOUNDED $count ${watch.elapsedMicroseconds}us');
    }
  });
  test(
    'dense straight samples reduce, retained six fields and bounds are exact',
    () {
      final original = createInkStroke(line(), brush, id: 'original');
      final result = InkCompaction.compact(original);
      expect(result.points.length, lessThan(original.points.length ~/ 2));
      expect(result.points.first.sameSampleAs(original.points.first), isTrue);
      expect(result.points.last.sameSampleAs(original.points.last), isTrue);
      expect(result.position, original.position);
      expect(result.width, original.width);
      expect(result.height, original.height);
      expect(result.id, original.id);
      for (final point in result.points) {
        expect(original.points.any(point.sameSampleAs), isTrue);
      }
    },
  );

  test(
    'stationary sensor changes, pause edges, dots and grain are retained',
    () {
      final points = [
        for (var i = 0; i < 20; i++)
          InkPoint(3, 4, time: i * 4, pressure: i.isEven ? .2 : .8),
      ];
      final original = createInkStroke(points, brush);
      expect(
        identical(InkCompaction.compact(original).points, original.points),
        isTrue,
      );
      for (final count in [1, 2, 3]) {
        final dot = createInkStroke(line(count), brush);
        expect(
          identical(InkCompaction.compact(dot).points, dot.points),
          isTrue,
        );
      }
      final pencil = createInkStroke(
        line(),
        const BrushPreset(kind: BrushKind.pencil, width: 4),
      );
      expect(
        identical(InkCompaction.compact(pencil).points, pencil.points),
        isTrue,
      );
      final paused = line();
      paused[50] = paused[50].copyWith(time: 1000);
      for (var i = 51; i < paused.length; i++) {
        paused[i] = paused[i].copyWith(time: 1000 + (i - 50) * 4);
      }
      final compact = InkCompaction.compact(createInkStroke(paused, brush));
      expect(compact.points.any((p) => p.time == 196), isTrue);
      expect(compact.points.any((p) => p.time == 1000), isTrue);
    },
  );

  test(
    'pressure pulse, speed variation, sharp corner and reversals survive',
    () {
      final points = line();
      points[44] = points[44].copyWith(pressure: 1);
      points[45] = points[45].copyWith(pressure: .1);
      final result = InkCompaction.compact(createInkStroke(points, brush));
      expect(result.points.any((p) => p.pressure == 1), isTrue);
      expect(result.points.any((p) => p.pressure == .1), isTrue);
      final corner = createInkStroke([
        for (var i = 0; i < 50; i++) InkPoint(i.toDouble(), 0, time: i * 4),
        for (var i = 0; i < 50; i++)
          InkPoint(49, i.toDouble(), time: (50 + i) * 4),
      ], brush);
      final reduced = InkCompaction.compact(corner);
      expect(reduced.points.any((p) => p.x == 49 && p.y == 0), isTrue);
      final reverse = createInkStroke([
        ...line(50),
        for (var i = 0; i < 50; i++)
          InkPoint(24.5 - i * .5, 20, time: (50 + i) * 4),
      ], brush);
      expect(
        InkCompaction.compact(reverse).points.any((p) => p.x == 24.5),
        isTrue,
      );
      final speedPoints = [
        for (var i = 0; i < 100; i++)
          InkPoint(i.toDouble(), 0, time: (i ~/ 2) * 21 + (i.isOdd ? 1 : 0)),
      ];
      final speed = createInkStroke(speedPoints, const BrushPreset(width: 4));
      final compact = InkCompaction.compact(speed);
      expect(compact.points.length, greaterThanOrEqualTo(90));
    },
  );

  test(
    'disabled brush sensors still preserve imported tilt/pressure extrema',
    () {
      final points = line();
      points[40] = points[40].copyWith(
        tilt: 1,
        orientation: math.pi,
        pressure: 1,
      );
      final original = createInkStroke(
        points,
        const BrushPreset(
          pressureEnabled: false,
          speedEnabled: false,
          tiltEnabled: false,
        ),
      );
      final compact = InkCompaction.compact(original);
      expect(
        compact.points.any(
          (p) => p.tilt == 1 && p.pressure == 1 && p.orientation == math.pi,
        ),
        isTrue,
      );
    },
  );

  test(
    'commit integrates reduction; undo redo retains exact reduced object',
    () {
      final editor = EditorController(Notebook.blank());
      final result = editor.addInk(line(), brush);
      expect(result.points.length, lessThan(50));
      editor.undo();
      expect(editor.page.objects, isEmpty);
      editor.redo();
      expect(identical(editor.page.objects.single, result), isTrue);
      editor.dispose();
    },
  );

  test('cooperative notebook compaction preserves non ink, IDs, media and transforms', () async {
    final object = createInkStroke(line(), brush).copyWith(
      position: const Offset(-20, 30),
      rotation: .4,
      scaleX: -2,
      scaleY: .6,
      groupId: 'group',
    );
    final image = NoteObject(
      id: 'image',
      type: ObjectType.image,
      assetId: 'pixels',
    );
    final note = Notebook(
      id: 'book',
      title: 'book',
      pages: [
        NotePage(id: 'page', objects: [object, image]),
      ],
    );
    final result = await compactNotebookInk(note);
    final ink = result.pages.single.objects.first;
    expect(ink.position, object.position);
    expect(ink.rotation, object.rotation);
    expect(ink.scaleX, object.scaleX);
    expect(ink.scaleY, object.scaleY);
    expect(ink.groupId, object.groupId);
    expect(identical(result.pages.single.objects.last, image), isTrue);
    expect(note.pages.single.objects.first.points.length, 100);
  });

  test(
    'import reuses exact copied samples without merging object state',
    () async {
      final original = createInkStroke(line(), brush, id: 'original');
      final copy = NoteObject.fromJson(original.toJson()).copyWith(
        id: 'copy',
        position: const Offset(200, 300),
        rotation: .7,
        groupId: 'other-group',
        locked: true,
      );
      expect(identical(original.points, copy.points), isFalse);
      final changedPressure = copy.copyWith(
        id: 'pressure',
        points: [
          for (var i = 0; i < copy.points.length; i++)
            if (i == 47)
              copy.points[i].copyWith(pressure: .9)
            else
              copy.points[i],
        ],
      );
      final changedScale = copy.copyWith(id: 'scale', scaleY: 2);
      final changedBrush = copy.copyWith(id: 'brush', smoothing: .1);
      final negativeZero = copy.copyWith(
        id: 'signed-azimuth',
        points: [
          copy.points.first.copyWith(orientation: -0.0),
          ...copy.points.skip(1),
        ],
      );
      final secondPage = [
        copy,
        changedPressure,
        changedScale,
        changedBrush,
        negativeZero,
      ];
      final imported = await compactNotebookInk(
        Notebook(
          id: 'book',
          title: 'book',
          pages: [
            NotePage(id: 'first-page', objects: [original]),
            NotePage(id: 'second-page', objects: secondPage),
          ],
        ),
      );
      final result = imported.pages.last.objects;
      final shared = imported.pages.first.objects.single.points;
      expect(shared.length, lessThan(original.points.length));
      expect(identical(result.first.points, shared), isTrue);
      for (var i = 0; i < secondPage.length; i++) {
        expect(
          result[i].toJson(),
          InkCompaction.compact(secondPage[i]).toJson(),
        );
        if (i > 0) expect(identical(result[i].points, shared), isFalse);
      }
      expect(result.last.points.first.orientation.isNegative, isTrue);
    },
  );

  test(
    'unchanged imported copies share the validated immutable samples',
    () async {
      final original = createInkStroke(
        line(),
        const BrushPreset(kind: BrushKind.pencil, width: 3),
        id: 'original',
      );
      final copy = NoteObject.fromJson(original.toJson())
          .copyWith(id: 'copy', locked: true, position: const Offset(140, 140));
      expect(identical(original.points, copy.points), isFalse);
      final imported = await compactNotebookInk(
        Notebook(
          id: 'book',
          title: 'book',
          pages: [
            NotePage(id: 'paper', objects: [original, copy]),
          ],
        ),
      );
      final [first, second] = imported.pages.single.objects;
      expect(first.points.length, original.points.length);
      expect(identical(first.points, second.points), isTrue);
      expect(second.toJson(), InkCompaction.compact(copy).toJson());
    },
  );

  test(
    'native import stores the compact model; backup restore remains exact',
    () async {
      final source = await LibraryRepository.open(store: MemoryKeyValueStore());
      final original = Notebook(
        id: 'source',
        title: 'source',
        pages: [
          NotePage(id: 'page', objects: [createInkStroke(line(), brush)]),
        ],
      );
      await source.saveNotebook(original);
      final archive = await source.exportNative(original.id);
      final backup = await source.exportBackup();
      final store = MemoryKeyValueStore();
      final target = await LibraryRepository.open(store: store);
      final imported = await target.importNative(archive);
      expect(imported.pages.single.objects.single.points.length, lessThan(50));
      final exported = await target.exportNative(imported.id);
      expect(
        const SafeArchiveCodec()
            .decode(exported)
            .snapshot
            .notebooks
            .single
            .pages
            .single
            .objects
            .single
            .points
            .length,
        imported.pages.single.objects.single.points.length,
      );
      await target.restoreBackup(backup, replace: true);
      expect(
        (await target.loadNotebook(original.id))
            .pages
            .single
            .objects
            .single
            .points
            .length,
        100,
      );
      source.dispose();
      target.dispose();
    },
  );
}
