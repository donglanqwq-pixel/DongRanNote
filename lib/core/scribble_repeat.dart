import 'dart:convert';
import 'dart:ui';

import 'geometry.dart';
import 'models.dart';
import 'scribble_range/member_geometry.dart';
import 'scribble_repeat_forest.dart';
import 'scribble_repeat_geometry.dart';

/// Existing page content, placed in the real gesture's coordinate frame.
/// [clip] stays page-local; [offset] places that page relative to the gesture.
class ScribbleRepeatPage {
  const ScribbleRepeatPage({
    required this.clip,
    required this.objects,
    this.offset = Offset.zero,
  });
  final Rect clip;
  final Offset offset;
  final List<NoteObject> objects;
}

/// Fixed repeated-body intent inference. It never edits ink.
/// Prepared geometry is bounded and keyed by immutable object identity, not ID.
class ScribbleRepeatIntent {
  ScribbleRepeatIntent.fromJson(String source, {bool resolveIntrinsic = false})
    : this.fromMap(
        jsonDecode(source) as Map<String, dynamic>,
        resolveIntrinsic: resolveIntrinsic,
      );

  ScribbleRepeatIntent.fromMap(
    Map<String, dynamic> model, {
    this.resolveIntrinsic = false,
  }) : forest = ScribbleRepeatForest(model);

  ScribbleRepeatIntent._session(this.forest, this.resolveIntrinsic);

  /// Reuse the read-only forest without sharing document geometry or identities.
  ScribbleRepeatIntent newSession() =>
      ScribbleRepeatIntent._session(forest, resolveIntrinsic);

  final ScribbleRepeatForest forest;
  final bool resolveIntrinsic;
  final _identities = Expando<int>();
  final _bounds = Expando<Rect>();
  final _cache = <int, _BodyEntry>{};
  int _nextIdentity = 0;
  static const _capacity = 256;

  /// Unknown/invalid context or exhausted work rejects only this proposal.
  /// Upper bounds avoid querying page content when intrinsic geometry rejects.
  double? score(
    List<Offset> path,
    List<double> intrinsic,
    Iterable<ScribbleRepeatPage> Function() context, {
    int maxWork = 1000000,
    double? threshold,
  }) {
    try {
      final cutoff = threshold ?? forest.threshold;
      if (!cutoff.isFinite || cutoff < 0 || cutoff > 1) {
        throw const FormatException('Invalid intent threshold');
      }
      final probabilityBounds = forest.intrinsicBounds(intrinsic);
      if (probabilityBounds.upper <= cutoff) {
        return null;
      }
      // This is the same forest's universal lower bound, not another vote.
      // Legacy explicit add-on callers retain their previous context contract.
      if (resolveIntrinsic && probabilityBounds.lower > cutoff) {
        return probabilityBounds.lower;
      }
      final budget = GeometryWorkBudget(limit: maxWork);
      budget.take(path.length);
      final bounds = boundsOfPoints(path);
      final bodies = <PreparedRepeatBody>[];
      final clips = Map<PreparedRepeatBody, Rect>.identity();
      for (final page in context()) {
        budget.take(1);
        final clip = page.clip.shift(page.offset);
        if (!_finite(clip) || clip.isEmpty) return null;
        if (!_intersects(clip, bounds)) continue;
        for (final object in page.objects) {
          budget.take(1);
          if (object.type != ObjectType.ink ||
              object.locked ||
              object.opacity <= 0 ||
              (object.color >> 24) == 0 ||
              object.points.isEmpty) {
            continue;
          }
          // Weak, scalar metadata does not retain the source object or samples.
          // Charge the raw scan even when its bounds were already computed.
          budget.take(object.points.length);
          final localBounds = _bounds[object] ??= boundsOfPoints(
            object.points.map((p) => objectToPage(object, p.offset)),
          );
          if (!_intersects(localBounds.shift(page.offset), bounds)) continue;
          final id = _identities[object] ??= ++_nextIdentity;
          final entry = _cache.remove(id);
          PreparedRepeatBody body;
          budget.take(object.points.length);
          if (entry == null || entry.offset != page.offset) {
            body = prepareRepeatBody([
              for (final p in object.points)
                objectToPage(object, p.offset) + page.offset,
            ], budget);
          } else {
            body = entry.body.reuse(budget);
          }
          _cache[id] = _BodyEntry(page.offset, body);
          if (_cache.length > _capacity) _cache.remove(_cache.keys.first);
          bodies.add(body);
          clips[body] = clip;
        }
      }
      final repeated = extractRepeatFeatures(
        path,
        bodies,
        budget,
        visibleCrossing: (body, p) => _contains(clips[body]!, p),
      );
      if (repeated == null) return null;
      final value = forest.probability([...intrinsic, ...repeated]);
      return value > cutoff ? value : null;
    } on GeometryWorkBudgetExceeded {
      return null;
    } on FormatException {
      return null;
    }
  }
}

class _BodyEntry {
  _BodyEntry(this.offset, this.body);
  final Offset offset;
  final PreparedRepeatBody body;
}

bool _finite(Rect r) =>
    r.left.isFinite && r.top.isFinite && r.right.isFinite && r.bottom.isFinite;
bool _intersects(Rect a, Rect b) =>
    a.left <= b.right &&
    a.right >= b.left &&
    a.top <= b.bottom &&
    a.bottom >= b.top;
bool _contains(Rect r, Offset p) =>
    p.dx >= r.left && p.dx <= r.right && p.dy >= r.top && p.dy <= r.bottom;
