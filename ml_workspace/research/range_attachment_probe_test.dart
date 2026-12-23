// Read-only attribution diagnostics. Labels never enter production selection.
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble_range/member_context.dart';
import 'package:lightweight_notes/core/scribble_range/member_geometry.dart';

List<double> box(Rect r) => [r.left, r.top, r.right, r.bottom];

void main() {
  test('describe intrinsic attachment without changing original geometry', () {
    final input = jsonDecode(
      utf8.decode(
        gzip.decode(
          File(const String.fromEnvironment('ATTACHMENT_INPUT'))
              .readAsBytesSync(),
        ),
      ),
    ) as Map;
    final output = File(const String.fromEnvironment('ATTACHMENT_OUTPUT'));
    expect(output.existsSync(), false);
    final pages = <String, MemberContext>{};
    final partitions = <String, ContentPartition>{};
    for (final entry in (input['pages'] as Map).entries) {
      final objects = [
        for (final raw in entry.value['objects']) NoteObject.fromJson(raw),
      ];
      final context = prepareMemberContext(objects);
      expect(
        context,
        isNotNull,
        reason: 'Explicit diagnostic context must resolve',
      );
      pages[entry.key] = context!;
      partitions[entry.key] = partitionContent(
        context.geometry,
        budget: GeometryWorkBudget(limit: 100000000),
      );
    }
    final results = <Map<String, dynamic>>[];
    for (final row in input['rows']) {
      final context = pages[row['page_key']]!;
      final partition = partitions[row['page_key']]!;
      final trace = [
        for (final p in row['points'])
          Offset((p[0] as num).toDouble(), (p[1] as num).toDouble()),
      ];
      for (final id in row['targets']) {
        final points = context.geometry[id]!;
        final bounds = boundsOfPoints(points);
        final scale = partition.localScales[id]!;
        final block = partition.blocks.singleWhere(
          (b) => b.members.contains(id),
        );
        final budget = GeometryWorkBudget(limit: 100000000);
        final gap = memberCenterlineGap(points, trace, budget);
        budget.take(points.length);
        var length = 0.0;
        for (var i = 1; i < points.length; i++) {
          length += (points[i] - points[i - 1]).distance;
        }
        final outcome = (row['outcomes'] as Map?)?[id] as Map?;
        double? retainedFraction;
        if (outcome != null && length > 0) {
          retainedFraction = outcome['status'] == 'unchanged'
              ? 1
              : (outcome['remaining_fragments'] as List).fold<double>(
                      0,
                      (sum, fragment) =>
                          sum + (fragment['length'] as num).toDouble(),
                    ) /
                    length;
        }
        final center = partition.bodyCenters[id]!;
        var centerGap = double.infinity;
        for (var i = 1; i < trace.length; i++) {
          centerGap = math.min(
            centerGap,
            distanceToSegment(center, trace[i - 1], trace[i]),
          );
        }
        final peers = <Map<String, dynamic>>[];
        for (final peer in context.geometry.entries) {
          if (peer.key == id || partition.roles[peer.key] == 'structure') {
            continue;
          }
          final other = boundsOfPoints(peer.value);
          if (!bounds.inflate(3 * scale).overlaps(other.inflate(1e-8))) {
            continue;
          }
          peers.add({
            'id': peer.key,
            'role': partition.roles[peer.key],
            'status': row['statuses'][peer.key],
            'bounds': box(other),
            'body_center': [
              partition.bodyCenters[peer.key]!.dx,
              partition.bodyCenters[peer.key]!.dy,
            ],
            'same_block': block.members.contains(peer.key),
            'gap': memberCenterlineGap(points, peer.value, budget),
          });
        }
        peers.sort(
          (a, b) => (a['gap'] as double).compareTo(b['gap'] as double),
        );
        results.add({
          'unit': row['id'],
          'object_id': id,
          'diagnostic_role': row['diagnostic_role'],
          'role': partition.roles[id],
          'scale': scale,
          'bounds': box(bounds),
          'body_center': [center.dx, center.dy],
          'trace_gap': gap,
          'length': length,
          'length_over_scale': length / scale,
          'endpoint_gap_over_scale':
              (points.first - points.last).distance / scale,
          'endpoint_gap_over_length': length == 0
              ? null
              : (points.first - points.last).distance / length,
          'status': outcome?['status'],
          'retained_length_fraction': retainedFraction,
          'trace_gap_over_scale': gap / scale,
          'center_trace_gap_over_scale': centerGap / scale,
          'block_members': block.members,
          'block_bodies': block.bodies,
          'block_bounds': box(block.bounds),
          'block_kind': block.kind,
          'peers': peers,
          'diagnostic_work': budget.used,
        });
      }
    }
    output.writeAsStringSync(
      jsonEncode({
        'role': 'attachment_diagnostic_not_training_truth',
        'rows': results,
      }),
    );
    expect(results.length, input['expected_objects']);
    print(
      'Attachment diagnostics: ${results.length} objects, ${pages.length} pages',
    );
  }, timeout: const Timeout(Duration(minutes: 2)));
}
