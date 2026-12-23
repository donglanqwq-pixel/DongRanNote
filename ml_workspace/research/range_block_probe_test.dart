// Inspect original block membership of saved changed outcomes, without editing.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble_range/member_context.dart';
import 'package:lightweight_notes/core/scribble_range/member_geometry.dart';

void main() {
  test('record block structure behind local support changes', () {
    final input = jsonDecode(
      utf8.decode(
        gzip.decode(
          File(const String.fromEnvironment('BLOCK_INPUT')).readAsBytesSync(),
        ),
      ),
    );
    final delta = jsonDecode(
      File(const String.fromEnvironment('BLOCK_DELTA')).readAsStringSync(),
    );
    final output = File(const String.fromEnvironment('BLOCK_OUTPUT'));
    expect(output.existsSync(), false);
    final rows = <Map<String, dynamic>>[];
    for (final unitId in {for (final r in delta['changes']) r['unit']}) {
      final unit = (input['units'] as List).singleWhere(
        (u) => u['id'] == unitId,
      );
      final pageIds = {for (final f in unit['fragments']) f['page_id']};
      for (final page in pageIds) {
        final objects = [
          for (final j in input['pages'][page]['objects'])
            NoteObject.fromJson(j),
        ];
        final context = prepareMemberContext(objects);
        expect(context, isNotNull);
        final partition = partitionContent(
          context!.geometry,
          budget: GeometryWorkBudget(limit: 8000000),
        );
        for (final change in delta['changes']) {
          if (change['unit'] != unitId) continue;
          final id = change['object_id'];
          for (final block in partition.blocks.where(
            (b) => b.members.contains(id),
          )) {
            rows.add({
              'unit': unitId,
              'object_id': id,
              'label': change['label'],
              'block_kind': block.kind,
              'members': block.members.toList(),
              'bodies': block.bodies.toList(),
              'role': partition.roles[id],
              'local_scale': partition.localScales[id],
            });
          }
        }
      }
    }
    output.writeAsStringSync(
      jsonEncode({
        'role': 'original_block_membership_diagnostic',
        'rows': rows,
      }),
    );
  });
}
