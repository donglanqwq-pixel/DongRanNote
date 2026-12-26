import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui';

import 'scribble_repeat.dart';

enum ScribbleSensitivity { conservative, standard, sensitive }

const defaultScribbleSensitivity = ScribbleSensitivity.standard;
const _minimumSafeReversals = 3;

/// Context-dependent add-on; the v1 geometry/model contract stays unchanged.
const scribbleContextRoute = 'coherent_sweep_contact_v1';
const scribbleRepeatRoute = 'body_repeat_runtime12_v1';

ScribbleSensitivity resolveScribbleSensitivity(Object? configured) =>
    configured is ScribbleSensitivity
    ? configured
    : ScribbleSensitivity.values.firstWhere(
        (s) => s.name == configured,
        orElse: () => defaultScribbleSensitivity,
      );

/// These names and their order are a versioned contract with ml_workspace.
const scribbleFeatureSchema = 'scribble_geometry_v1';
const scribbleFeatureNames = <String>[
  'reversals',
  'path_ratio',
  'revisit_ratio',
  'straightness',
  'turn_ratio',
  'extent',
  'duration_ms',
];

class ScribbleFeatures {
  const ScribbleFeatures(this.values, {this.covarianceRatio});
  final List<double> values;

  /// Derived from the same 96 samples; the serialized v1 vector stays seven fields.
  final double? covarianceRatio;
  double get reversals => values[0];
  double get pathRatio => values[1];
  double get revisitRatio => values[2];
  double get straightness => values[3];
  double get turnRatio => values[4];
  double get extent => values[5];
  double get durationMs => values[6];
  Map<String, double> toJson() =>
      Map.fromIterables(scribbleFeatureNames, values);
}

class ScribbleResult {
  const ScribbleResult({
    required this.isErase,
    required this.confidence,
    required this.reason,
    this.features,
  });
  final bool isErase;
  final double confidence;
  final String reason;
  final ScribbleFeatures? features;
}

/// On-device intent inference only. This class cannot modify any document.
/// Unified resources make one bounded forest decision. Explicit v1 rule and
/// logistic resources retain their existing reader and replay contracts.
/// Missing or incompatible models retain ordinary ink.
class ScribbleEraseRecognizer {
  ScribbleEraseRecognizer.disabled([this.disabledReason = 'model_missing']);
  ScribbleEraseRecognizer._(this._model) : disabledReason = null;
  ScribbleEraseRecognizer._unified(this._unifiedIntent, this._unifiedThresholds)
    : disabledReason = null;

  Map<String, dynamic>? _model;
  String? disabledReason;
  ScribbleRepeatIntent? _repeatIntent;
  ScribbleRepeatIntent? _unifiedIntent;
  Map<ScribbleSensitivity, double> _unifiedThresholds = const {};
  bool get available => _model != null || _unifiedIntent != null;
  String? get modelKind =>
      _unifiedIntent != null ? 'unified_forest' : _model?['kind'] as String?;
  bool get repeatedBodyAvailable =>
      _repeatIntent != null || _unifiedIntent != null;

  /// An optional extra asset must never disable the original recognizer.
  bool loadRepeatedBodyModel(String source) {
    if (_unifiedIntent != null) return false;
    try {
      _repeatIntent = ScribbleRepeatIntent.fromJson(source);
      return true;
    } catch (_) {
      _repeatIntent = null;
      return false;
    }
  }

  factory ScribbleEraseRecognizer.fromJson(String source) {
    try {
      final decoded = jsonDecode(source);
      if (decoded is Map<String, dynamic> &&
          decoded['recognizer'] == 'unified_intent_v1') {
        final intent = ScribbleRepeatIntent.fromMap(
          decoded,
          resolveIntrinsic: true,
        );
        final saved = decoded['sensitivity_thresholds'];
        if (saved is! Map<String, dynamic>) {
          return ScribbleEraseRecognizer.disabled('model_thresholds_missing');
        }
        final thresholds = <ScribbleSensitivity, double>{};
        for (final mode in ScribbleSensitivity.values) {
          final value = saved[mode.name];
          if (value is! num || !value.isFinite || value < 0 || value > 1) {
            return ScribbleEraseRecognizer.disabled('model_invalid_thresholds');
          }
          thresholds[mode] = value.toDouble();
        }
        if (thresholds[ScribbleSensitivity.standard] !=
                intent.forest.threshold ||
            thresholds[ScribbleSensitivity.conservative]! <
                intent.forest.threshold ||
            thresholds[ScribbleSensitivity.sensitive]! >
                intent.forest.threshold) {
          return ScribbleEraseRecognizer.disabled('model_invalid_thresholds');
        }
        return ScribbleEraseRecognizer._unified(intent, thresholds);
      }
      if (decoded is! Map<String, dynamic> ||
          decoded['version'] != 1 ||
          decoded['feature_schema'] != scribbleFeatureSchema ||
          jsonEncode(decoded['feature_names']) !=
              jsonEncode(scribbleFeatureNames) ||
          !['rule_baseline', 'logistic'].contains(decoded['kind'])) {
        return ScribbleEraseRecognizer.disabled('model_incompatible');
      }
      final limits = decoded['limits'];
      if (limits is! Map<String, dynamic>) {
        return ScribbleEraseRecognizer.disabled('model_limits_missing');
      }
      for (final key in [
        'min_reversals',
        'min_path_ratio',
        'min_revisit_ratio',
        'max_straightness',
        'min_extent',
      ]) {
        if (limits[key] is! num ||
            !(limits[key] as num).toDouble().isFinite ||
            (limits[key] as num) < 0) {
          return ScribbleEraseRecognizer.disabled('model_invalid_limits');
        }
      }
      if ((limits['min_reversals'] as num) < _minimumSafeReversals ||
          (limits['min_path_ratio'] as num) < 3 ||
          (limits['min_revisit_ratio'] as num) > 1 ||
          (limits['max_straightness'] as num) > 1) {
        return ScribbleEraseRecognizer.disabled('model_unsafe_limits');
      }
      if (decoded['kind'] == 'logistic') {
        for (final field in ['weights', 'means', 'scales']) {
          final data = decoded[field];
          if (data is! List ||
              data.length != scribbleFeatureNames.length ||
              data.any((v) => v is! num || !v.toDouble().isFinite)) {
            return ScribbleEraseRecognizer.disabled('model_invalid_parameters');
          }
        }
        if ((decoded['scales'] as List).any((v) => (v as num) <= 0) ||
            decoded['bias'] is! num ||
            !(decoded['bias'] as num).toDouble().isFinite ||
            decoded['threshold'] is! num ||
            (decoded['threshold'] as num) < .9 ||
            (decoded['threshold'] as num) > 1) {
          return ScribbleEraseRecognizer.disabled('model_invalid_parameters');
        }
      }
      return ScribbleEraseRecognizer._(decoded);
    } catch (_) {
      return ScribbleEraseRecognizer.disabled('model_corrupt');
    }
  }

  static ScribbleEraseRecognizer load(String json) =>
      ScribbleEraseRecognizer.fromJson(json);

  /// Parsed model parameters are read-only; inference failures and prepared
  /// document geometry belong to an individual editor, never the model owner.
  ScribbleEraseRecognizer newSession() {
    final ScribbleEraseRecognizer session;
    if (_unifiedIntent case final intent?) {
      session = ScribbleEraseRecognizer._unified(
        intent.newSession(),
        _unifiedThresholds,
      );
    } else if (_model != null) {
      session = ScribbleEraseRecognizer._(_model);
    } else {
      session = ScribbleEraseRecognizer.disabled(disabledReason!);
    }
    session._repeatIntent = _repeatIntent?.newSession();
    return session;
  }

  ScribbleResult classify(
    List<Offset> points, {
    bool hasInkTargets = true,
    double durationMs = 0,
    ScribbleSensitivity sensitivity = defaultScribbleSensitivity,
    bool Function(Offset axis)? hasOpposingInkContact,
    Iterable<ScribbleRepeatPage> Function()? repeatedBodyContext,
  }) {
    if (!available) {
      return ScribbleResult(
        isErase: false,
        confidence: 0,
        reason: disabledReason!,
      );
    }
    if (!hasInkTargets) {
      return const ScribbleResult(
        isErase: false,
        confidence: 0,
        reason: 'no_ink_target',
      );
    }
    try {
      final features = extractScribbleFeatures(points, durationMs: durationMs);
      if (features == null) {
        return const ScribbleResult(
          isErase: false,
          confidence: 0,
          reason: 'insufficient_path',
        );
      }
      if (_unifiedIntent case final intent?) {
        final covariance = features.covarianceRatio;
        if (covariance == null) {
          return ScribbleResult(
            isErase: false,
            confidence: 0,
            reason: 'insufficient_path',
            features: features,
          );
        }
        double? score;
        try {
          score = intent.score(
            points,
            [...features.values.take(5), covariance],
            repeatedBodyContext ??
                () => throw const FormatException('Unknown body context'),
            threshold: _unifiedThresholds[sensitivity],
          );
        } catch (_) {
          // A failed context provider retains this stroke, not a legacy vote.
        }
        return ScribbleResult(
          isErase: score != null,
          confidence: score ?? 0,
          reason: score != null ? 'unified_intent' : 'retain_ink',
          features: features,
        );
      }
      final limits = _model!['limits'] as Map<String, dynamic>;
      final reversalAdjustment = switch (sensitivity) {
        ScribbleSensitivity.conservative => 1,
        ScribbleSensitivity.standard => 0,
        ScribbleSensitivity.sensitive => -1,
      };
      // Sensitivity changes how many repeated passes are needed, while every
      // mode retains the same density floor to protect ordinary handwriting.
      final minimumReversals = math.max(
        _minimumSafeReversals,
        (limits['min_reversals'] as num) + reversalAdjustment,
      );
      final eligible =
          features.reversals >= minimumReversals &&
          features.pathRatio >= (limits['min_path_ratio'] as num) &&
          features.revisitRatio >= (limits['min_revisit_ratio'] as num) &&
          features.straightness <= (limits['max_straightness'] as num) &&
          features.extent >= (limits['min_extent'] as num);
      var score =
          (.7 +
                  .03 * math.min(features.reversals, 8) +
                  .13 * features.revisitRatio +
                  .04 * (1 - features.straightness))
              .clamp(0.0, .999);
      var threshold = sensitivity == ScribbleSensitivity.conservative
          ? .96
          : .92;
      if (_model!['kind'] == 'logistic') {
        var z = (_model!['bias'] as num).toDouble();
        final weights = _model!['weights'] as List;
        final means = _model!['means'] as List;
        final scales = _model!['scales'] as List;
        for (var i = 0; i < features.values.length; i++) {
          z +=
              (weights[i] as num) *
              (features.values[i] - (means[i] as num)) /
              (scales[i] as num);
        }
        score = 1 / (1 + math.exp(-z.clamp(-40.0, 40.0)));
        threshold = math.max(
          threshold,
          (_model!['threshold'] as num).toDouble(),
        );
      }
      final erase = eligible && score >= threshold;
      // Never change old hits, conservative mode or trained-model inference.
      // Contact is deliberately lazy: broad-phase target bounds cannot grant
      // this additional intent decision, and context-free replay stays v1.
      if (!erase &&
          modelKind == 'rule_baseline' &&
          sensitivity != ScribbleSensitivity.conservative &&
          hasOpposingInkContact != null) {
        final sweep = extractCoherentScribbleSweep(points, features);
        if (sweep != null) {
          var contact = false;
          try {
            contact = hasOpposingInkContact(sweep.axis);
          } catch (_) {
            // A context probe failure must not disable the existing model.
          }
          if (contact) {
            return ScribbleResult(
              isErase: true,
              confidence: .92,
              reason: scribbleContextRoute,
              features: features,
            );
          }
        }
      }
      if (!erase &&
          modelKind == 'rule_baseline' &&
          sensitivity != ScribbleSensitivity.conservative &&
          _repeatIntent != null &&
          repeatedBodyContext != null &&
          features.covarianceRatio != null) {
        double? extraScore;
        try {
          extraScore = _repeatIntent!.score(points, [
            ...features.values.take(5),
            features.covarianceRatio!,
          ], repeatedBodyContext);
        } catch (_) {
          // Context failure rejects the extra proposal, not existing inference.
        }
        if (extraScore != null) {
          return ScribbleResult(
            isErase: true,
            confidence: extraScore,
            reason: scribbleRepeatRoute,
            features: features,
          );
        }
      }
      return ScribbleResult(
        isErase: erase,
        confidence: eligible ? score : math.min(score, .49),
        reason: erase ? 'repeated_overlap' : 'retain_ink',
        features: features,
      );
    } catch (_) {
      _model = null;
      _unifiedIntent = null;
      disabledReason = 'inference_failure';
      return const ScribbleResult(
        isErase: false,
        confidence: 0,
        reason: 'inference_failure',
      );
    }
  }
}

/// Geometry is translation/rotation invariant and sampled by arc length.
/// O(n + 96²), irrespective of input sampling rate or a long stroke's n.
ScribbleFeatures? extractScribbleFeatures(
  List<Offset> input, {
  double durationMs = 0,
}) {
  if (input.length < 4 || !durationMs.isFinite || durationMs < 0) return null;
  final clean = <Offset>[];
  var totalLength = 0.0;
  for (final point in input) {
    if (!point.dx.isFinite || !point.dy.isFinite) return null;
    if (clean.isNotEmpty) {
      final d = (point - clean.last).distance;
      if (d < 1e-5) continue;
      totalLength += d;
    }
    clean.add(point);
  }
  if (clean.length < 4 || totalLength < 1) return null;
  const count = 96;
  final points = <Offset>[clean.first];
  var segment = 1;
  var traversed = 0.0;
  var segmentLength = (clean[1] - clean[0]).distance;
  for (var i = 1; i < count - 1; i++) {
    final target = totalLength * i / (count - 1);
    while (segment < clean.length - 1 && traversed + segmentLength < target) {
      traversed += segmentLength;
      segment++;
      segmentLength = (clean[segment] - clean[segment - 1]).distance;
    }
    final t = ((target - traversed) / segmentLength).clamp(0.0, 1.0);
    points.add(Offset.lerp(clean[segment - 1], clean[segment], t)!);
  }
  points.add(clean.last);
  var diameter2 = 0.0;
  var mean = Offset.zero;
  for (var i = 0; i < points.length; i++) {
    mean += points[i];
    for (var j = 0; j < i; j++) {
      diameter2 = math.max(diameter2, (points[i] - points[j]).distanceSquared);
    }
  }
  final diameter = math.sqrt(diameter2);
  if (diameter < .001) return null;
  mean /= points.length.toDouble();
  var xx = 0.0;
  var xy = 0.0;
  var yy = 0.0;
  for (final point in points) {
    final d = point - mean;
    xx += d.dx * d.dx;
    xy += d.dx * d.dy;
    yy += d.dy * d.dy;
  }
  final angle = .5 * math.atan2(2 * xy, xx - yy);
  var axis = Offset(math.cos(angle), math.sin(angle));
  // Equal covariance eigenvalues have no principal direction. atan2 would
  // choose one from floating-point noise and change intent after rotation.
  // Anchor only this numerical tie to the first meaningful trajectory vector.
  const covarianceRelativeTolerance = 1e-10;
  final eigenvalueGap = math.sqrt((xx - yy) * (xx - yy) + 4 * xy * xy);
  if (eigenvalueGap <= (xx + yy) * covarianceRelativeTolerance) {
    for (final point in points) {
      final delta = point - mean;
      if (delta.distanceSquared > diameter2 * 1e-12) {
        axis = delta / delta.distance;
        break;
      }
    }
  }
  final projections = points
      .map((p) => (p.dx - mean.dx) * axis.dx + (p.dy - mean.dy) * axis.dy)
      .toList();
  final swing = diameter * .18;
  var direction = 0;
  var extreme = projections.first;
  var reversals = 0;
  for (final p in projections.skip(1)) {
    if (direction == 0) {
      if ((p - extreme).abs() >= swing) {
        direction = p > extreme ? 1 : -1;
        extreme = p;
      }
    } else if (direction > 0) {
      if (p > extreme) extreme = p;
      if (extreme - p >= swing) {
        reversals++;
        direction = -1;
        extreme = p;
      }
    } else {
      if (p < extreme) extreme = p;
      if (p - extreme >= swing) {
        reversals++;
        direction = 1;
        extreme = p;
      }
    }
  }
  var revisits = 0;
  final revisit2 = diameter2 * .011025; // radius = 10.5% of extent
  for (var i = 9; i < points.length; i++) {
    for (var j = 0; j <= i - 9; j++) {
      if ((points[i] - points[j]).distanceSquared < revisit2) {
        revisits++;
        break;
      }
    }
  }
  var totalTurn = 0.0;
  for (var i = 2; i < points.length; i++) {
    final a = points[i - 1] - points[i - 2];
    final b = points[i] - points[i - 1];
    final norm = a.distance * b.distance;
    if (norm > 1e-9) {
      // atan2 is stable near collinear segments where acos(dot / norm)
      // magnifies insignificant platform floating-point differences.
      totalTurn += math.atan2(
        (a.dx * b.dy - a.dy * b.dx).abs(),
        a.dx * b.dx + a.dy * b.dy,
      );
    }
  }
  final covarianceMajor = math.max(
    (xx + yy + eigenvalueGap) / (2 * count),
    1e-12,
  );
  final covarianceMinor = math.max(
    (xx + yy - eigenvalueGap) / (2 * count),
    0.0,
  );
  return ScribbleFeatures([
    reversals.toDouble(),
    totalLength / diameter,
    revisits / (points.length - 9),
    (clean.last - clean.first).distance / totalLength,
    totalTurn / math.pi,
    diameter,
    durationMs,
  ], covarianceRatio: math.sqrt(covarianceMinor / covarianceMajor));
}

/// Raw segment tangents, weighted by length, identify a motion axis rather
/// than the spatial covariance axis (which can follow drift across the page).
class CoherentScribbleSweep {
  const CoherentScribbleSweep(this.axis, this.concentration, this.reversals);
  final Offset axis;
  final double concentration;
  final int reversals;
}

const _minimumSweepExtent = 10.0;
const _minimumSweepRevisit = .5;
const _strongSweepRevisitFloor = .4;
const _strongSweepConcentration = .9;
const _strongSweepAxisTravelRatio = 7.2;
const _minimumSweepReversals = 4;
const _sweepScaleReferenceExtent = 64.0;
const _sweepReferenceAmplitude = 12.0;
const _regularSweepAmplitudeVariation = .1;
const _regularSweepSpacingVariation = .2;

bool _isRegularAdvancingSweep(List<Offset> turns, Offset axis) {
  if (turns.length < 4) return false;
  final amplitudes = <double>[], spacings = <double>[];
  var advanceDirection = 0;
  for (var i = 1; i < turns.length; i++) {
    final delta = turns[i] - turns[i - 1];
    amplitudes.add((delta.dx * axis.dx + delta.dy * axis.dy).abs());
    final spacing = -delta.dx * axis.dy + delta.dy * axis.dx;
    if (spacing.abs() <= 1e-5) return false;
    final direction = spacing > 0 ? 1 : -1;
    if (advanceDirection != 0 && direction != advanceDirection) return false;
    advanceDirection = direction;
    spacings.add(spacing.abs());
  }
  double variation(List<double> values) {
    final mean = values.reduce((a, b) => a + b) / values.length;
    final variance =
        values.fold<double>(
          0,
          (sum, value) => sum + (value - mean) * (value - mean),
        ) /
        values.length;
    return math.sqrt(variance) / mean;
  }

  return variation(amplitudes) <= _regularSweepAmplitudeVariation &&
      variation(spacings) <= _regularSweepSpacingVariation;
}

/// Length-weighted direction of the passes, independent of their drift.
({Offset axis, double concentration})? estimateScribbleMotionAxis(
  List<Offset> points,
) {
  var cosine = 0.0, sine = 0.0, length = 0.0;
  for (var i = 1; i < points.length; i++) {
    final d = points[i] - points[i - 1];
    final n = d.distance;
    if (!n.isFinite) return null;
    if (n < 1e-5) continue;
    cosine += (d.dx * d.dx - d.dy * d.dy) / n;
    sine += 2 * d.dx * d.dy / n;
    length += n;
  }
  if (length < 1) return null;
  final concentration = math.sqrt(cosine * cosine + sine * sine) / length;
  final angle = .5 * math.atan2(sine, cosine);
  final axis = Offset(math.cos(angle), math.sin(angle));
  return (axis: axis, concentration: concentration);
}

CoherentScribbleSweep? extractCoherentScribbleSweep(
  List<Offset> points,
  ScribbleFeatures features,
) {
  if (features.extent < _minimumSweepExtent ||
      features.pathRatio < 3.6 ||
      features.revisitRatio < _strongSweepRevisitFloor ||
      features.straightness > .28) {
    return null;
  }
  final motion = estimateScribbleMotionAxis(points);
  if (motion == null || motion.concentration < .75) return null;
  final (:axis, :concentration) = motion;
  double project(Offset p) => p.dx * axis.dx + p.dy * axis.dy;
  var minimum = project(points.first), maximum = minimum, travel = 0.0;
  var prior = minimum;
  for (final point in points.skip(1)) {
    final value = project(point);
    minimum = math.min(minimum, value);
    maximum = math.max(maximum, value);
    travel += (value - prior).abs();
    prior = value;
  }
  final span = maximum - minimum;
  // Repeated local sweeps can advance far along their motion axis. Their
  // excursion threshold must not grow with the whole advancing trajectory.
  // Keep the same lower density floor along the motion axis: sparse small
  // oscillations must not qualify merely because the excursion cap is reached.
  if (span < 1e-5 || travel / span < 3.6) return null;
  final requiresStrongSweep = features.revisitRatio < _minimumSweepRevisit;
  if (requiresStrongSweep &&
      (concentration < _strongSweepConcentration ||
          travel / span < _strongSweepAxisTravelRatio)) {
    return null;
  }
  final amplitude = math.max(
    _sweepReferenceAmplitude *
        math.min(1.0, features.extent / _sweepScaleReferenceExtent),
    math.min(32.0, span * .18),
  );
  var extreme = project(points.first), direction = 0, reversals = 0;
  var extremeStart = points.first, extremeEnd = points.first;
  // A turn can be a flat segment perpendicular to the motion axis. Its
  // geometric midpoint is invariant under collinear sampling and rotation;
  // selecting one nearly tied sample is not.
  final projectionTolerance = math.max(1.0, span) * 1e-9;
  final turns = <Offset>[];
  for (final point in points.skip(1)) {
    final value = project(point);
    if (direction == 0) {
      if ((value - extreme).abs() >= amplitude) {
        direction = value > extreme ? 1 : -1;
        extreme = value;
        extremeStart = extremeEnd = point;
      }
    } else if (direction > 0) {
      if (value > extreme + projectionTolerance) {
        extreme = value;
        extremeStart = extremeEnd = point;
      } else if ((value - extreme).abs() <= projectionTolerance) {
        extreme = math.max(extreme, value);
        extremeEnd = point;
      }
      if (extreme - value >= amplitude) {
        reversals++;
        turns.add((extremeStart + extremeEnd) / 2);
        extreme = value;
        extremeStart = extremeEnd = point;
        direction = -1;
      }
    } else {
      if (value < extreme - projectionTolerance) {
        extreme = value;
        extremeStart = extremeEnd = point;
      } else if ((value - extreme).abs() <= projectionTolerance) {
        extreme = math.min(extreme, value);
        extremeEnd = point;
      }
      if (value - extreme >= amplitude) {
        reversals++;
        turns.add((extremeStart + extremeEnd) / 2);
        extreme = value;
        extremeStart = extremeEnd = point;
        direction = 1;
      }
    }
  }
  // Only the newly admitted small-scale route needs this regular-pattern
  // check. Repeated passes over the same place are not advancing hatching.
  if (features.extent < _sweepScaleReferenceExtent &&
      _isRegularAdvancingSweep(turns, axis)) {
    return null;
  }
  // When the sample-based revisit statistic is weak, only densely repeated,
  // tightly aligned passes may compensate; real opposing contact still gates
  // the intent decision.
  final minimumReversals = requiresStrongSweep
      ? 2 * _minimumSweepReversals
      : _minimumSweepReversals;
  return reversals >= minimumReversals
      ? CoherentScribbleSweep(axis, concentration, reversals)
      : null;
}
