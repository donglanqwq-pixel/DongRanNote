import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble.dart';
import 'package:lightweight_notes/core/scribble_contact.dart';

List<Offset> _sweep() =>
    List.generate(18, (i) => Offset(i.isEven ? 0 : 100, i * 10.0));

NoteObject _ink(List<Offset> points) => createInkStroke(
  [for (final p in points) InkPoint(p.dx, p.dy)],
  const BrushPreset(
    kind: BrushKind.ballpoint,
    width: 2,
    pressureEnabled: false,
    speedEnabled: false,
    tiltEnabled: false,
  ),
);

ScribbleContactPage _page(
  List<List<Offset>> fragments,
  List<NoteObject> objects, {
  Rect clip = const Rect.fromLTWH(-10, -10, 300, 300),
}) => ScribbleContactPage(clip: clip, fragments: fragments, objects: objects);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late String model;
  late ScribbleEraseRecognizer recognizer;
  setUp(() {
    model = File('assets/models/model_config.json').readAsStringSync();
    recognizer = ScribbleEraseRecognizer.load(model);
  });

  test(
    'coherent motion corrects spatial-axis drift only with real contact',
    () {
      final path = _sweep();
      final ink = _ink(const [Offset(50, 80), Offset(50, 100)]);
      final old = recognizer.classify(path);
      expect(old.isErase, false);
      expect(old.features!.reversals, 0);
      final result = recognizer.classify(
        path,
        hasOpposingInkContact: (axis) => hasOpposingScribbleInkContact([
          _page([path], [ink]),
        ], axis),
      );
      expect(result.isErase, true);
      expect(result.reason, scribbleContextRoute);
      expect(result.features!.toJson(), old.features!.toJson());
      expect(
        recognizer.classify(path, hasOpposingInkContact: (_) => false).isErase,
        false,
      );
    },
  );

  test('motion geometry survives rotation and collinear subdivision', () {
    for (final angle in [0.0, .4, math.pi / 2, 2.9]) {
      final points = _sweep();
      Offset transform(Offset p) =>
          Offset(
            p.dx * math.cos(angle) - p.dy * math.sin(angle),
            p.dx * math.sin(angle) + p.dy * math.cos(angle),
          ) +
          const Offset(500, -200);
      for (final divisions in [1, 7]) {
        final path = [
          for (var i = 1; i < points.length; i++)
            for (var j = 0; j < divisions; j++)
              transform(Offset.lerp(points[i - 1], points[i], j / divisions)!),
          transform(points.last),
        ];
        final result = recognizer.classify(
          path,
          hasOpposingInkContact: (_) => true,
        );
        expect(result.isErase, true);
        expect(result.reason, scribbleContextRoute);
      }
    }
  });

  test('weak revisit requires more and better aligned full-width passes', () {
    ScribbleFeatures features(double revisit) =>
        ScribbleFeatures([1, 10, revisit, .15, 10, 190, 300]);
    final dense = _sweep();
    final fewPasses = dense.take(8).toList();
    final lessAligned = dense.map((p) => Offset(p.dx, p.dy * 3)).toList();
    expect(
      extractCoherentScribbleSweep(dense, features(.45))!.reversals,
      greaterThanOrEqualTo(8),
    );
    expect(extractCoherentScribbleSweep(fewPasses, features(.45)), isNull);
    expect(extractCoherentScribbleSweep(lessAligned, features(.45)), isNull);
    expect(extractCoherentScribbleSweep(dense, features(.39)), isNull);
    expect(extractCoherentScribbleSweep(fewPasses, features(.5)), isNotNull);
  });

  test('old hits, small paths, sparse motion and conservative never probe', () {
    final sparse = [
      const Offset(0, 0),
      const Offset(100, 0),
      for (var i = 0; i < 7; i++) Offset(i.isEven ? 70 : 100, (i + 1) * .5),
    ];
    var probes = 0;
    bool probe(Offset _) {
      probes++;
      return true;
    }

    final baseline = List.generate(
      15,
      (i) => Offset(i.isEven ? 0 : 100, i * 2.0),
    );
    expect(
      recognizer.classify(baseline, hasOpposingInkContact: probe).isErase,
      true,
    );
    expect(
      recognizer
          .classify(
            _sweep().map((p) => p / 4).toList(),
            hasOpposingInkContact: probe,
          )
          .isErase,
      false,
    );
    for (final sensitivity in ScribbleSensitivity.values) {
      expect(
        recognizer
            .classify(
              sparse,
              sensitivity: sensitivity,
              hasOpposingInkContact: probe,
            )
            .isErase,
        false,
      );
    }
    expect(
      recognizer
          .classify(
            _sweep(),
            sensitivity: ScribbleSensitivity.conservative,
            hasOpposingInkContact: probe,
          )
          .isErase,
      false,
    );
    expect(
      recognizer
          .classify(
            _sweep(),
            hasInkTargets: false,
            hasOpposingInkContact: probe,
          )
          .isErase,
      false,
    );
    expect(probes, 0);
  });

  test('local repeated axis travel survives long-distance progression', () {
    final path = <Offset>[Offset.zero];
    for (var i = 0; i < 10; i++) {
      path.add(Offset(i * 20.0 + 60, 0));
      path.add(Offset(i * 20.0 + 20, 0));
    }
    expect(recognizer.classify(path).isErase, false);
    final features = extractScribbleFeatures(path)!;
    expect(features.extent, greaterThan(200));
    expect(features.revisitRatio, greaterThanOrEqualTo(.5));
    for (final mode in [
      ScribbleSensitivity.standard,
      ScribbleSensitivity.sensitive,
    ]) {
      expect(
        recognizer
            .classify(
              path,
              sensitivity: mode,
              hasOpposingInkContact: (_) => true,
            )
            .isErase,
        true,
      );
    }
    final lowRevisit = ScribbleFeatures([...features.values]..[2] = .49);
    expect(extractCoherentScribbleSweep(path, lowRevisit), isNull);
    final incoherent = [
      for (var i = 0; i < 12; i++) ...[
        Offset(i * 20.0, 0),
        Offset(i * 20.0 + 60, 0),
        Offset(i * 20.0 + 60, 60),
        Offset(i * 20.0 + 20, 60),
        Offset(i * 20.0 + 20, 0),
      ],
    ];
    expect(extractCoherentScribbleSweep(incoherent, features), isNull);
  });

  test('trained models retain their old inference path', () {
    final data = jsonDecode(model) as Map<String, dynamic>;
    data.addAll({
      'kind': 'logistic',
      'weights': List.filled(7, 0),
      'means': List.filled(7, 0),
      'scales': List.filled(7, 1),
      'bias': 10,
      'threshold': .92,
    });
    final trained = ScribbleEraseRecognizer.load(jsonEncode(data));
    expect(trained.available, true);
    var called = false;
    expect(
      trained
          .classify(
            _sweep(),
            hasOpposingInkContact: (_) {
              called = true;
              return true;
            },
          )
          .isErase,
      false,
    );
    expect(called, false);
  });

  test('probe exceptions retain ink without disabling the baseline', () {
    expect(
      recognizer
          .classify(
            _sweep(),
            hasOpposingInkContact: (_) => throw StateError('context'),
          )
          .isErase,
      false,
    );
    expect(recognizer.available, true);
  });

  test(
    'contact requires actual segments in both directions, not bounds or IDs',
    () {
      final path = _sweep();
      final target = _ink(const [Offset(50, 80), Offset(50, 100)]);
      bool contact(List<List<Offset>> parts, List<NoteObject> objects) =>
          hasOpposingScribbleInkContact([
            _page(parts, objects),
          ], const Offset(1, 0));
      expect(contact([path], [target]), true);
      expect(contact([path], [target.copyWith(id: 'unrelated')]), true);
      expect(contact([path], []), false);
      expect(contact([path], [target.copyWith(locked: true)]), false);
      expect(contact([path], [target.copyWith(opacity: 0)]), false);
      expect(contact([path], [target.copyWith(color: 0)]), false);
      expect(
        contact(
          [
            [const Offset(0, 85), const Offset(100, 85)],
          ],
          [target],
        ),
        false,
      );
      final misses = _ink(const [Offset(0, 100), Offset(100, 200)]);
      expect(
        contact(
          [
            [const Offset(5, 190), const Offset(20, 190), const Offset(5, 190)],
          ],
          [misses],
        ),
        false,
      );
    },
  );

  test(
    'clip and fragment boundaries never invent contacts or page bridges',
    () {
      final target = _ink(const [Offset(50, 40), Offset(50, 60)]);
      final path = const [Offset(0, 50), Offset(100, 50), Offset(0, 50)];
      expect(
        hasOpposingScribbleInkContact([
          _page([path], [target], clip: const Rect.fromLTWH(0, 0, 30, 100)),
        ], const Offset(1, 0)),
        false,
      );
      expect(
        hasOpposingScribbleInkContact([
          _page(
            [
              [path[0]],
              [path[1]],
              [path[2]],
            ],
            [target],
          ),
        ], const Offset(1, 0)),
        false,
      );
      expect(
        hasOpposingScribbleInkContact([
          _page([path], []),
          _page([], [target]),
        ], const Offset(1, 0)),
        false,
      );
      expect(
        hasOpposingScribbleInkContact([
          _page([path], [target], clip: const Rect.fromLTWH(40, 40, 20, 20)),
        ], const Offset(1, 0)),
        true,
      );
    },
  );

  test('a single dot suffices and completed evidence stops extra work', () {
    final path = const [Offset(0, 50), Offset(100, 50), Offset(0, 50)];
    final dot = _ink(const [Offset(50, 50)]);
    final excessive = List.generate(30000, (_) => dot.copyWith(locked: true));
    expect(
      hasOpposingScribbleInkContact([
        _page([path], [dot, ...excessive]),
      ], const Offset(1, 0)),
      true,
    );
  });

  test('tilted elliptical nib uses its minor axis for inscribed contact', () {
    final dot = createInkStroke(
      [InkPoint(50, 50, tilt: math.pi / 2, orientation: 0)],
      const BrushPreset(
        kind: BrushKind.pencil,
        width: 20,
        pressureEnabled: false,
        speedEnabled: false,
        tiltEnabled: true,
      ),
    );
    final sample = inkDisplaySamples(dot).single;
    final major = sample.width / 2;
    final minor = major * inkNibMinorRatio(sample.point, dot.brushPreset);
    expect(major, greaterThan(minor));
    // Stay inside the rendered long axis but outside the inscribed circle.
    // The current nib measures wider than earlier brush versions at full tilt.
    final outsideDy = (minor + major) / 2;
    expect(
      buildInkOutline(dot).contains(sample.point.offset + Offset(0, outsideDy)),
      isTrue,
    );
    List<Offset> sweepAt(double dy) => [
      Offset(0, 50 + dy),
      Offset(100, 50 + dy),
      Offset(0, 50 + dy),
    ];
    final outside = sweepAt(outsideDy);
    expect(
      hasOpposingScribbleInkContact([
        _page([outside], [dot]),
      ], const Offset(1, 0)),
      false,
    );
    final inside = sweepAt(minor / 2);
    expect(
      hasOpposingScribbleInkContact([
        _page([inside], [dot]),
      ], const Offset(1, 0)),
      true,
    );
  });

  test(
    'bounded display tessellation is identical within its allocation cap',
    () {
      final object = _ink(const [
        Offset(0, 0),
        Offset(100, 200),
        Offset(200, -200),
        Offset(300, 0),
      ]);
      for (final smoothing in [0.0, .4, 1.0]) {
        final stroke = object.copyWith(smoothing: smoothing);
        final expected = inkDisplaySamples(stroke);
        expect(
          inkDisplaySamplesWithinBudget(
            stroke,
            maxSamples: expected.length - 1,
          ),
          isNull,
        );
        final actual = inkDisplaySamplesWithinBudget(
          stroke,
          maxSamples: expected.length,
        )!;
        expect(
          [
            for (final sample in actual)
              [...sample.point.toJson(), sample.width],
          ],
          [
            for (final sample in expected)
              [...sample.point.toJson(), sample.width],
          ],
        );
      }
    },
  );

  test('high subdivision import rejects before full display allocation', () {
    final target = _ink(
      List.generate(
        1000,
        (i) => Offset(i.isEven ? 0 : 10000, i.isEven ? 0 : 10000),
      ),
    );
    // Each sharp corner needs the production ceiling of 64 samples; the
    // bounded helper admits at most the requested 32, not the full >60000.
    expect(inkDisplaySamplesWithinBudget(target, maxSamples: 32), isNull);
    expect(
      hasOpposingScribbleInkContact([
        _page([_sweep()], [target]),
      ], const Offset(1, 0)),
      false,
    );
  });

  test('budget exhaustion fails only the additional contact proposal', () {
    final path = _sweep();
    final target = _ink(const [Offset(50, 80), Offset(50, 100)]);
    expect(
      hasOpposingScribbleInkContact(
        [
          _page([path], [target]),
        ],
        const Offset(1, 0),
        maxComparisons: 1,
      ),
      false,
    );
    final result = recognizer.classify(
      path,
      hasOpposingInkContact: (axis) => hasOpposingScribbleInkContact(
        [
          _page([path], [target]),
        ],
        axis,
        maxComparisons: 1,
      ),
    );
    expect(result.isErase, false);
    expect(result.reason, 'retain_ink');
  });
}
