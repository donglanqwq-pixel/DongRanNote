"""Explain feature-stage refusals on a paired, output-equivalent trace copy."""
import argparse
from pathlib import Path

from ml_workspace.datasets.action_workflow import write_new
from ml_workspace.research.normalize_actions import read
from ml_workspace.research.trace_selection_generator import replace_once


HELPER = r'''
Map<String, List<double>>? researchMemberFeatures(
  MemberContext? context,
  Set<String> ids,
  List<List<Offset>> fragments,
) {
  var segments = 0, checks = 0;
  for (final path in fragments) {
    segments += path.length > 1 ? path.length - 1 : path.length;
  }
  var reason = context == null ? 'context_unavailable'
      : segments == 0 || segments > memberMaxGestureSegments
          ? 'gesture_segment_budget' : 'allowed';
  if (reason == 'allowed') {
    for (final id in ids) {
      final points = context!.geometry[id];
      if (points == null) { reason = 'missing_member'; break; }
      checks += (4 * points.length + 125) * segments;
      if (checks > memberMaxDistanceChecks) {
        reason = 'member_distance_budget'; break;
      }
    }
  }
  final result = context?.features(ids, fragments);
  if (result != null && reason == 'member_distance_budget') reason = 'allowed_by_index';
  assert(reason.startsWith('allowed') == (result != null));
  researchSelectionTrace.add({
    'stage': 'member_feature_refusal_reason', 'reason': reason,
    'segments': segments, 'estimated_checks_until_refusal': checks,
    'max_checks': memberMaxDistanceChecks,
    'source_members': context?.source.length,
    'source_raw_points': context?.source.fold<int>(0, (n, o) => n + o.points.length),
    'requested_members': {for (final id in ids) id: context?.geometry[id]?.length},
  });
  return result;
}
'''

DISTANCE_WORK = r'''
void researchCountFeatureWork(MemberContext context, Set<String> ids,
    List<List<Offset>> fragments) {
  final scales = intrinsicLocalScales(context.geometry, requestedIds: ids);
  final members = <Map<String, dynamic>>[];
  var total = 0;
  for (final id in ids) {
    measured.researchDistanceWork = 0;
    final features = measured.memberDistanceFeatures(context.geometry[id]!, fragments, scales[id]!);
    final work = measured.researchDistanceWork;
    final reference = memberDistanceFeatures(context.geometry[id]!, fragments, scales[id]!);
    assert(features.length == reference.length);
    for (var i = 0; i < features.length; i++) {
      assert(features[i] == reference[i] || features[i].isNaN && reference[i].isNaN);
    }
    total += work;
    members.add({'id':id,'distance_work':work,'features':features,
      'features_exactly_equal':true});
  }
  researchSelectionTrace.add({'stage':'counterfactual_member_distance_work',
    'actual_distance_work':total,'original_limit':memberMaxDistanceChecks,
    'members':members,'runtime_refusal_preserved':true});
}
'''

TURN_WORK = r'''
var researchTurnWorkActive = false;
var researchTurnEdgeTests = 0;
void researchCountTurnWork(List<_InkRegion> entries, Set<String> removed,
    List<Offset> hull, int originalEstimate) {
  final rows = <Map<String, dynamic>>[];
  researchTurnEdgeTests = 0;
  researchTurnWorkActive = true;
  try {
    for (final e in entries) {
      if (removed.contains(e.object.id)) continue;
      final start = researchTurnEdgeTests;
      final page = [for (final s in e.display) objectToPage(e.object, s.point.offset)];
      final turn = rangeTurnGeometry(page, hull);
      var vertical = true;
      final d = Offset(0, e.bounds.height * _rowVerticalCompletionRatio);
      // Visit every point, even after a disproof, so stored point order cannot
      // decide which optional stage fits the budget.
      for (final p in page) {
        if (_inside(p-d, p+d, hull) == null) vertical = false;
      }
      rows.add({'id':e.object.id, 'turn':turn, 'vertical_reachable':vertical,
        'edge_tests':researchTurnEdgeTests-start});
    }
  } finally { researchTurnWorkActive = false; }
  researchSelectionTrace.add({'stage':'counterfactual_turn_feature_work',
    'actual_edge_tests':researchTurnEdgeTests,'original_estimate':originalEstimate,
    'original_limit':_DirectContactBudget.maxComparisons,
    'members':rows,'hull':[for(final p in hull)[p.dx,p.dy]],
    'runtime_refusal_preserved':true});
}
'''


def prepare(trace, output, distance_work=False, turn_work=False):
    trace, output = Path(trace), Path(output)
    if output.exists():
        raise FileExistsError('Use a fresh feature-gate trace directory')
    native = read(trace/'native-traces.json.gz')
    selected = set()
    for scene in native['scenes']:
        diagnostics = next((t for t in scene['trace']
                            if t['stage'] == 'diagnostic_rows_snapshot'), None)
        if scene['population'] == 'normal' or (diagnostics and any(
                t['stage'] in ('member_budget', 'learned_budget') and not t['allowed']
                for t in diagnostics['rows'])):
            selected.add(scene['unit'])
    data = read(trace/'input.json.gz')
    scenes = [s for s in data['scenes'] if s['unit'] in selected]
    if len(scenes) != len(selected):
        raise ValueError('Feature-gate trace requires exact source scene identities')
    manifest = read(trace/'instrumented/manifest.json')
    for name in manifest['hooks']:
        source = (trace/'instrumented'/name).read_text(encoding='utf-8')
        if name == 'traced_eraser.dart':
            if distance_work:
                source = "import 'measured_member_geometry.dart' as measured;\n" + source
            source = replace_once(source, 'final features = context?.features(',
                                  'final features = researchMemberFeatures(context,')
            # Archived paired traces measured the optional batch separately.
            if 'final additional = context!.features(' in source:
                source = replace_once(source, 'final additional = context!.features(',
                                      'final additional = researchMemberFeatures(context,')
            source = replace_once(source, "  final delimiters = _pairedDelimiterDecisions(entries, clipped, recallAnchors);",
                "  researchSelectionTrace.add({'stage':'initial_learned_gate_reason',\n"
                "    'allow_learned':allowLearned,'entry_count':entries.length,\n"
                "    'remaining_entries':entries.where((e)=>!removed.contains(e.object.id)).length,\n"
                "    'hull_vertices':hull.length,'geometry_work':learnedGeometryWork,\n"
                "    'allowed':learnedGeometryAllowed});\n"
                "  final delimiters = _pairedDelimiterDecisions(entries, clipped, recallAnchors);")
            source += HELPER
            if distance_work:
                source = replace_once(source,
                    '  final result = context?.features(ids, fragments);',
                    "  final result = context?.features(ids, fragments);\n"
                    "  if (result == null && context != null && reason == 'member_distance_budget') {\n"
                    "    researchCountFeatureWork(context, ids, fragments);\n  }")
                source += DISTANCE_WORK
            if turn_work:
                source = replace_once(source,
                    '  final delimiters = _pairedDelimiterDecisions(entries, clipped, recallAnchors);',
                    '  if (!learnedGeometryAllowed && allowLearned && entries.length <= 256) {\n'
                    '    researchCountTurnWork(entries, removed, hull, learnedGeometryWork);\n  }\n'
                    '  final delimiters = _pairedDelimiterDecisions(entries, clipped, recallAnchors);')
                source = replace_once(source,
                    '    final p = polygon[i], edge = polygon[(i + 1) % polygon.length] - p;',
                    '    if (researchTurnWorkActive) researchTurnEdgeTests++;\n'
                    '    final p = polygon[i], edge = polygon[(i + 1) % polygon.length] - p;')
                source += TURN_WORK
        target = output/'instrumented'/name
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(source, encoding='utf-8')
    if distance_work:
        root = Path(__file__).resolve().parents[2]/'lib/core/scribble_range'
        geometry = (root/'member_geometry.dart').read_text(encoding='utf-8')
        geometry = replace_once(geometry, "part 'content_partition.dart';",
            "part 'measured_content_partition.dart';\nint researchDistanceWork = 0;")
        geometry = replace_once(geometry,
            'double _pointDistance(Offset q, Offset a, Offset b) {',
            'double _pointDistance(Offset q, Offset a, Offset b) {\n  researchDistanceWork++;')
        geometry = replace_once(geometry,
            '        final c = starts[i], d = ends[i];',
            '        researchDistanceWork++;\n        final c = starts[i], d = ends[i];')
        partition = (root/'content_partition.dart').read_text(encoding='utf-8')
        partition = replace_once(partition, "part of 'member_geometry.dart';",
            "part of 'measured_member_geometry.dart';")
        (output/'instrumented/measured_member_geometry.dart').write_text(geometry, encoding='utf-8')
        (output/'instrumented/measured_content_partition.dart').write_text(partition, encoding='utf-8')
    pages = {s['page_key']: data['pages'][s['page_key']] for s in scenes}
    write_new(output/'input.json.gz', dict(pages=pages, scenes=scenes))
    (output/'residual_trace_test.dart').write_text(
        (trace/'residual_trace_test.dart').read_text(encoding='utf-8'), encoding='utf-8')
    write_new(output/'trace-plan.json', dict(scenes=len(scenes),
        marked_scenes=sum(s['population'] == 'marked' for s in scenes),
        normal_controls=sum(s['population'] == 'normal' for s in scenes),
        production_modified=False, model_modified=False, budget_modified=False,
        paired_complete_geometry_required=True, distance_work_probe=distance_work,
        turn_work_probe=turn_work,
        distance_work_units='one point/segment projection or one crossing-pair broad test'))
    print('Prepared refusal/control scenes:', len(scenes))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--trace', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--distance-work', action='store_true')
    parser.add_argument('--turn-work', action='store_true')
    args = parser.parse_args()
    prepare(args.trace, args.output, args.distance_work, args.turn_work)
