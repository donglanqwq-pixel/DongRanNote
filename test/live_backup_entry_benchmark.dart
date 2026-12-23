import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/safe_archive.dart';

void main() {
  test('compare fresh preparation with the cache-envelope roundtrip', () async {
    const pageCount = 5, strokes = 120, samples = 240;
    final note = Notebook(
      id: 'dense',
      title: 'Synthetic restore timings',
      pages: [
        for (var p = 0; p < pageCount; p++)
          NotePage(
            id: 'p$p',
            objects: [
              for (var j = 0; j < strokes; j++)
                NoteObject(
                  id: 'o${p}_$j',
                  type: ObjectType.ink,
                  points: [
                    for (var i = 0; i < samples; i++)
                      InkPoint(
                        i * .125,
                        (j * 2 + i * .175 + p / 3),
                        time: i * 3.125,
                        pressure: (i % 67) / 67,
                        tilt: (p + j) / 173,
                        orientation: (i % 53) / -61,
                      ),
                  ],
                ),
            ],
          ),
      ],
    );
    Future<PreparedNotebookExportEntry> envelope() async =>
        parsePreparedNotebookExportEntry(
          (await prepareNotebookExportEntry(note, shouldContinue: () => true))!,
        );
    final expected = (await envelope()).digest;
    expect((await prepareLiveNotebookExportEntry(note)).digest, expected);
    final paths = {
      'envelope': envelope,
      'direct': () => prepareLiveNotebookExportEntry(note),
    };
    for (var run = 0; run < 6; run++) {
      final entries = run.isOdd ? paths.entries.toList().reversed : paths.entries;
      for (final path in entries) {
        final clock = Stopwatch()..start();
        final result = await path.value();
        final milliseconds = (clock.elapsedMicroseconds / 1000).toStringAsFixed(1);
        expect(result.pointCount, pageCount * strokes * samples);
        expect(result.digest, expected);
        print('PREP run=$run path=${path.key} timeMs=$milliseconds');
      }
    }
  });
}
