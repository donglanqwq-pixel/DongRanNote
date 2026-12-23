// Private corpus evaluation. Input is prepared by production_replay_input.py.
import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble.dart';
import 'package:lightweight_notes/core/scribble_contact.dart';
import 'package:lightweight_notes/core/scribble_eraser.dart';

void main() {
  test('compare baseline and contextual sweep on source ink', () {
    const input = String.fromEnvironment('REPLAY_INPUT');
    const output = String.fromEnvironment('REPLAY_OUTPUT');
    final data = jsonDecode(
      utf8.decode(gzip.decode(File(input).readAsBytesSync())),
    );
    final model = ScribbleEraseRecognizer.load(
      File('assets/models/model_config.json').readAsStringSync(),
    );
    expect(model.available, isTrue);
    final cached = <String, List<(int, NoteObject)>>{};
    final rows = <Map<String, dynamic>>[];
    for (final r in data['cases']) {
      final pts = [for (final p in r['points']) Offset(p[0] * 1.0, p[1] * 1.0)];
      final result = <String, dynamic>{
        for (final k in [
          'id',
          'gesture',
          'group',
          'role',
          'label',
          'touchesEdge',
        ])
          if (r.containsKey(k)) k: r[k],
      };
      ScribbleContactPage? page;
      ScribbleContactPage? context() {
        final key = r['key'];
        if (key == null) return null;
        final p = data['pages'][key];
        final body = cached.putIfAbsent(
          key,
          () => [
            for (final o in p['objects'])
              (o[0] as int, NoteObject.fromJson(o[1])),
          ],
        );
        return page ??= ScribbleContactPage(
          clip: Rect.fromLTWH(0, 0, p['width'] * 1.0, p['height'] * 1.0),
          fragments: [pts],
          objects: [
            for (final b in body)
              if (r['prefix'] == null || b.$1 < r['prefix']) b.$2,
          ],
        );
      }

      for (final s in ScribbleSensitivity.values) {
        final base = model.classify(
          pts,
          hasInkTargets: r['target'],
          durationMs: r['ms'] * 1.0,
          sensitivity: s,
        );
        final candidate = model.classify(
          pts,
          hasInkTargets: r['target'],
          durationMs: r['ms'] * 1.0,
          sensitivity: s,
          hasOpposingInkContact: (axis) {
            final p = context();
            return p != null && hasOpposingScribbleInkContact([p], axis);
          },
        );
        result[s.name] = [base.isErase, candidate.isErase];
        if (s == ScribbleSensitivity.standard &&
            candidate.isErase &&
            (!base.isErase || r['label'] == 0)) {
          final p = context();
          if (p != null) {
            final erased = eraseScribbleInk(p.objects, pts);
            result['affectedStrokes'] = erased.affectedStrokes;
            result['aborted'] = erased.aborted;
          }
        }
        if (base.isErase) expect(candidate.isErase, isTrue, reason: r['id']);
      }
      rows.add(result);
    }
    expect(model.available, isTrue);
    File(output).writeAsStringSync(
      jsonEncode({'replacedRows': data['replacedRows'], 'rows': rows}),
    );
  });
}
