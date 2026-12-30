// Bounded context for range completion; base erasure does not depend on it.
import 'dart:math' as math;
import 'dart:ui';

import 'package:lightweight_notes/core/geometry.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';

import 'member_geometry.dart';

const memberMaxScalePairs = 1000000;
const memberMaxRawPoints = 25000;
const memberMaxDisplayPoints = 50000;
const memberMaxDistanceChecks = 300000;
const memberMaxGestureSegments = 2048;
MemberContext? _latest;
_MemberNeighborhood? _latestNeighborhood;

// Only metadata is cached for the latest immutable source. Weak references do
// not keep the rest of a closed page's raw ink alive for a small local query.
class _MemberNeighborhood {
  _MemberNeighborhood(List<NoteObject> source)
    : source = [for (final object in source) WeakReference(object)],
      bounds = {for (final object in source) object.id: objectBounds(object)};

  final List<WeakReference<NoteObject>> source;
  final Map<String, Rect> bounds;
  Set<String>? _seeds;
  Set<String>? _members;

  bool matches(List<NoteObject> objects) =>
      source.length == objects.length &&
      Iterable<int>.generate(objects.length)
          .every((i) => identical(source[i].target, objects[i]));

  Set<String>? members(Set<String> seeds) {
    final prior = _seeds;
    if (prior != null &&
        prior.length == seeds.length &&
        prior.containsAll(seeds)) {
      return _members;
    }
    _seeds = Set.of(seeds);
    _members = null;
    final selected = Set<String>.of(seeds);
    var frontier = seeds;
    var comparisons = 0;
    // Local-scale estimation needs a member's neighbors and those neighbors'
    // structural evidence. Keep both support hops, including outside the hull.
    // The 1.5 extent relation is the existing intrinsicLocalScales neighborhood.
    for (var hop = 0; hop < 2 && frontier.isNotEmpty; hop++) {
      // The original scan charges every source/frontier pair, including
      // already selected objects. Reserve exactly that work before publishing
      // this hop, while testing only candidates that can still add a member.
      comparisons += frontier.length * bounds.length;
      if (comparisons > memberMaxScalePairs) return null;
      // A member must satisfy the same 1.5-extent relation to some frontier
      // member. Their envelope and largest reach can disprove distant objects
      // before the pair scan. Keep the original squared-distance arithmetic,
      // including underflow, and reserve all original pair work above.
      Rect? frontierEnvelope;
      var largestFrontierExtent = 0.0;
      if (frontier.length > 1) {
        for (final id in frontier) {
          final a = bounds[id]!;
          frontierEnvelope = frontierEnvelope?.expandToInclude(a) ?? a;
          largestFrontierExtent = math.max(
            largestFrontierExtent,
            a.longestSide,
          );
        }
      }
      final next = <String>{};
      for (final entry in bounds.entries) {
        if (selected.contains(entry.key)) continue;
        final b = entry.value;
        if (frontierEnvelope != null) {
          final reach = 1.5 * math.max(largestFrontierExtent, b.longestSide);
          final dx = math.max(
            0.0,
            math.max(
              frontierEnvelope.left - b.right,
              b.left - frontierEnvelope.right,
            ),
          );
          final dy = math.max(
            0.0,
            math.max(
              frontierEnvelope.top - b.bottom,
              b.top - frontierEnvelope.bottom,
            ),
          );
          if (math.sqrt(dx * dx + dy * dy) > reach) {
            continue;
          }
        }
        for (final id in frontier) {
          final a = bounds[id]!;
          final dx = math.max(
            0.0,
            math.max(a.left - b.right, b.left - a.right),
          );
          final dy = math.max(
            0.0,
            math.max(a.top - b.bottom, b.top - a.bottom),
          );
          final support = 1.5 * math.max(a.longestSide, b.longestSide);
          if (math.sqrt(dx * dx + dy * dy) <= support) {
            next.add(entry.key);
            break;
          }
        }
      }
      selected.addAll(next);
      frontier = next;
    }
    return _members = selected;
  }
}

List<NoteObject>? _localMemberSource(
  List<NoteObject> source,
  Rect region,
  Set<String> requiredIds,
) {
  var neighborhood = _latestNeighborhood;
  if (neighborhood == null || !neighborhood.matches(source)) {
    neighborhood = _latestNeighborhood = _MemberNeighborhood(source);
  }
  final bounds = neighborhood.bounds;
  if (!requiredIds.every(bounds.containsKey)) return null;
  final seeds = {
    ...requiredIds,
    for (final entry in bounds.entries)
      if (entry.value.overlaps(region)) entry.key,
  };
  final selected = neighborhood.members(seeds);
  if (selected == null) return null;
  return [
    for (final object in source)
      if (selected.contains(object.id)) object,
  ];
}

/// Explicit gesture regions always prepare their bounded neighborhood, never
/// sampled or truncated ink. Callers without a region retain the full-page API.
MemberContext? prepareMemberContext(
  List<NoteObject> source, {
  Rect? region,
  Set<String> requiredIds = const {},
  List<Offset>? Function(NoteObject)? projected,
}) {
  if (region != null) {
    final local = _localMemberSource(source, region, requiredIds);
    if (local == null) return null;
    source = local;
  }
  if (source.length * source.length > memberMaxScalePairs) return null;
  var rawPoints = 0;
  for (final o in source) {
    rawPoints += o.points.length;
    if (rawPoints > memberMaxRawPoints) return null;
  }
  final old = _latest;
  if (old != null &&
      old.source.length == source.length &&
      Iterable<int>.generate(source.length)
          .every((i) => identical(source[i], old.source[i]))) {
    return old;
  }
  final priorObjects = {
    if (old != null)
      for (final o in old.source) o.id: o,
  };
  final geometry = <String, List<Offset>>{};
  var remaining = memberMaxDisplayPoints;
  for (final o in source) {
    // The contact graph already used the same smoothed page coordinates.
    // Reuse them without changing the raw or display sample ceilings.
    final retained = identical(priorObjects[o.id], o)
        ? old!.geometry[o.id]
        : projected?.call(o);
    if (retained != null) {
      if (retained.isEmpty || retained.length > remaining) return null;
      remaining -= retained.length;
      geometry[o.id] = retained;
      continue;
    }
    final display = inkDisplaySamplesWithinBudget(o, maxSamples: remaining);
    if (display == null || display.isEmpty) return null;
    remaining -= display.length;
    geometry[o.id] = [for (final s in display) objectToPage(o, s.point.offset)];
  }
  return _latest = MemberContext._(List.unmodifiable(source), geometry);
}

// Minimum: n endpoint projections, 2(n-1) projections and (n-1)
// intersections. Distribution adds up to 128 probe projections.
int memberDistanceWork(int points, int segments) =>
    (4 * points + 125) * segments;

class MemberContext {
  MemberContext._(this.source, this.geometry);
  final List<NoteObject> source;
  final Map<String, List<Offset>> geometry;
  final scales = <String, double>{};
  Map<String, List<double>>? features(
    Set<String> ids,
    List<List<Offset>> fragments,
  ) {
    var segments = 0;
    for (final path in fragments) {
      segments += path.length > 1 ? path.length - 1 : path.length;
    }
    if (segments == 0 || segments > memberMaxGestureSegments) return null;
    var checks = 0;
    for (final id in ids) {
      final points = geometry[id];
      if (points == null) return null;
      checks += memberDistanceWork(points.length, segments);
    }
    final missing = {
      for (final id in ids)
        if (!scales.containsKey(id)) id,
    };
    if (missing.isNotEmpty) {
      scales.addAll(intrinsicLocalScales(geometry, requestedIds: missing));
    }
    // Keep the existing preflight for calls it already admits. A larger
    // estimate may still fit with the exact segment index; meter that entire
    // query batch and publish nothing unless every member completes.
    final budget = checks > memberMaxDistanceChecks
        ? GeometryWorkBudget(limit: memberMaxDistanceChecks)
        : null;
    try {
      return memberDistanceFeatureBatch(
        {for (final id in ids) id: geometry[id]!},
        fragments,
        scales,
        budget: budget,
      );
    } on GeometryWorkBudgetExceeded {
      return null;
    }
  }
}
