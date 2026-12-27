// Replay captured range-model inputs only; no fitting or document edits.
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/scribble_range/range_model.g.dart';
import 'package:lightweight_notes/core/scribble_range/range_predictor.dart';
import 'package:lightweight_notes/core/scribble_range/range_supplement_model.g.dart';

double fixedTreeScore(Map<String, dynamic> model, List<double> values) {
  var raw = (model['base'] as num).toDouble();
  for (final tree in model['trees']) {
    var node = 0;
    while (tree[node][4] != true) {
      final split = tree[node];
      final value = values[split[0] as int];
      final left = value.isNaN ? split[6] == true : value <= (split[1] as num).toDouble();
      node = left ? split[2] as int : split[3] as int;
    }
    raw += (tree[node][5] as num).toDouble();
  }
  return 1 / (1 + math.exp(-raw));
}

Map read(String path) => jsonDecode(path.endsWith('.gz')
    ? utf8.decode(gzip.decode(File(path).readAsBytesSync()))
    : File(path).readAsStringSync()) as Map;

void main() {
  test('fixed range models replay actual recorded features without changing gates', () {
    final findings = read(const String.fromEnvironment('RANGE_FINDINGS'));
    final native = read(const String.fromEnvironment('RANGE_CAPTURE'));
    final output = File(const String.fromEnvironment('RANGE_FEATURE_OUTPUT'));
    expect(output.existsSync(), isFalse);
    final scenes = {for (final scene in native['scenes']) '${scene['unit']}|${scene['page_id']}': scene};
    final records = <Map<String, dynamic>>[];
    for (final residual in findings['rows']) {
      final scene = scenes['${residual['unit']}|${residual['page_id']}']!;
      final snapshots = (scene['trace'] as List).where((row) => row['stage'] == 'diagnostic_rows_snapshot');
      final base = <String, dynamic>{
        'unit': residual['unit'], 'page_id': residual['page_id'],
        'object_id': residual['object_id'], 'original_status': residual['status'],
      };
      if (snapshots.isEmpty) {
        records.add({...base, 'state': 'no_completion_snapshot_on_large_sweep_path'});
        continue;
      }
      final snapshot = snapshots.single, diagnostics = snapshot['rows'] as List;
      final before = diagnostics.singleWhere((row) => row['stage'] == 'before_rows');
      final matches = (before['entries'] as List).where((row) => row['id'] == residual['object_id']);
      if (matches.isEmpty || matches.single['member_motion'] == null) {
        records.add({...base, 'state': matches.isEmpty ? 'not_in_completion_entries' : 'no_production_member_motion'});
        continue;
      }
      final entry = matches.single;
      Map? best;
      for (final row in diagnostics.where((row) => row['stage'] == 'row')) {
        if (!(row['members'] as List).contains(entry['id'])) continue;
        final anchored = (row['anchors'] as List).isNotEmpty;
        final previousAnchored = best != null && (best['anchors'] as List).isNotEmpty;
        if (best == null || (anchored && !previousAnchored) ||
            (anchored == previousAnchored && (row['coverage'] as num) > (best['coverage'] as num))) {
          best = row;
        }
      }
      final features = rangeFeatures(entry, best);
      expect(features.every((value) => value.isFinite), isTrue);
      final primary = rangeScore(features);
      expect(primary, fixedTreeScore(rangeModel, features));
      final supplemental = fixedTreeScore(rangeSupplementModel, features);
      final ends = diagnostics.where((row) => row['stage'] == 'row_end').toList();
      final validEnd = ends.length == 1 &&
          ['row_failed', 'row_budget', 'split_budget', 'glyph_budget'].every((key) => ends.single[key] == false);
      final membershipCount = diagnostics.where((row) => row['stage'] == 'row')
          .fold<int>(0, (sum, row) => sum + (row['members'] as List).length);
      final geometrySupport = entry['clipped'] == true || best != null && (best['anchors'] as List).isNotEmpty;
      final primaryAccepted = primary >= (rangeModel['threshold'] as num);
      final supplementAccepted = geometrySupport && supplemental >= (rangeSupplementModel['threshold'] as num);
      records.add({...base, 'state': 'actual_feature_vector_scored',
        'features': features, 'primary': primary, 'supplement': supplemental,
        'primary_accepted': primaryAccepted, 'supported_supplement_accepted': supplementAccepted,
        'completed_row_evidence': validEnd, 'entry_count': (before['entries'] as List).length,
        'row_membership_count': membershipCount, 'geometry_support': geometrySupport,
        'reserved': (snapshot['reserved'] as List).contains(entry['id']),
        'vertical_reachable': entry['vertical_reachable'], 'clipped': entry['clipped'],
        'removed_at_entry': entry['removed'],
      });
    }
    expect(records, hasLength(101));
    output.writeAsStringSync(jsonEncode({'role': 'actual_frozen_range_inputs_not_intent_or_training',
      'primary_threshold': rangeModel['threshold'], 'supplement_threshold': rangeSupplementModel['threshold'],
      'rows': records, 'production_modified': false, 'training_run': false}));
    print('Recorded feature vectors scored: ${records.where((row) => row['state'] == 'actual_feature_vector_scored').length}');
  });
}
