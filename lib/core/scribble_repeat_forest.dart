// Fixed on-device ExtraTrees inference with the training input contract.
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

const scribbleRepeatFeatureNames = <String>[
  'reversals',
  'path_ratio',
  'revisit_ratio',
  'straightness',
  'turn_ratio',
  'cov_minor_major_ratio',
  'body_repeat_max_crossings',
  'body_repeat_multi_object_fraction',
  'body_repeat_redundant_fraction',
  'body_repeat_fourfold_object_count',
  'body_repeat_crossing_dispersion',
  'body_repeat_crossing_center_offset',
];

class ScribbleRepeatForest {
  ScribbleRepeatForest(Map<String, dynamic> json)
    : threshold = (json['threshold'] as num).toDouble(),
      _imputation = [for (final v in json['imputation']) (v as num).toDouble()],
      _trees = [
        for (final tree in json['trees'])
          _Tree(Map<String, dynamic>.from(tree)),
      ] {
    if (json['schema'] != 'scribble_body_repeat_forest_v1' ||
        json['input_cast'] != 'float32' ||
        jsonEncode(json['feature_names']) !=
            jsonEncode(scribbleRepeatFeatureNames) ||
        _imputation.length != 12 ||
        _imputation.any((v) => !v.isFinite) ||
        !threshold.isFinite ||
        threshold < 0 ||
        threshold > 1 ||
        _trees.isEmpty) {
      throw const FormatException('Incompatible repeated-body forest');
    }
  }

  final double threshold;
  final List<double> _imputation;
  final List<_Tree> _trees;

  Float32List _values(List<double?> values) {
    if (values.length > 12 || values.isEmpty) {
      throw const FormatException('Invalid feature vector length');
    }
    final cast = Float32List(values.length);
    for (var i = 0; i < values.length; i++) {
      final value = values[i] ?? _imputation[i];
      if (!value.isFinite) throw const FormatException('Nonfinite feature');
      cast[i] = value;
      if (!cast[i].isFinite) {
        throw const FormatException('Feature exceeds float32');
      }
    }
    return cast;
  }

  double probability(List<double?> features) {
    if (features.length != 12) {
      throw const FormatException('Expected twelve features');
    }
    final values = _values(features);
    var score = 0.0;
    for (final tree in _trees) {
      var node = 0, visited = 0;
      while (tree.feature[node] >= 0) {
        if (++visited > tree.feature.length) {
          throw const FormatException('Cyclic tree');
        }
        node = values[tree.feature[node]] <= tree.threshold[node]
            ? tree.left[node]
            : tree.right[node];
      }
      score += tree.probability[node];
    }
    return score / _trees.length;
  }

  // Unknown context branches keep both children possible. An upper bound at
  // or below the saved threshold can reject without any body-geometry query.
  ({double lower, double upper}) intrinsicBounds(List<double?> intrinsic) {
    if (intrinsic.length != 6) {
      throw const FormatException('Expected six intrinsic features');
    }
    final values = _values(intrinsic);
    var lower = 0.0, upper = 0.0;
    for (final tree in _trees) {
      final bound = tree.bounds(values);
      lower += bound.lower;
      upper += bound.upper;
    }
    return (lower: lower / _trees.length, upper: upper / _trees.length);
  }
}

class _Tree {
  _Tree(Map<String, dynamic> json)
    : feature = List<int>.from(json['feature']),
      threshold = [for (final v in json['threshold']) (v as num).toDouble()],
      left = List<int>.from(json['left']),
      right = List<int>.from(json['right']),
      probability = [
        for (final v in json['probability']) (v as num).toDouble(),
      ] {
    final size = feature.length;
    if (size == 0 ||
        threshold.length != size ||
        left.length != size ||
        right.length != size ||
        probability.length != size) {
      throw const FormatException('Inconsistent tree arrays');
    }
    for (var i = 0; i < size; i++) {
      if (!probability[i].isFinite ||
          probability[i] < 0 ||
          probability[i] > 1 ||
          !threshold[i].isFinite ||
          feature[i] >= 12 ||
          (feature[i] >= 0 &&
              (left[i] <= i ||
                  left[i] >= size ||
                  right[i] <= i ||
                  right[i] >= size))) {
        throw const FormatException('Invalid forward-only tree');
      }
    }
    _minimum = List<double>.filled(size, 0);
    _maximum = List<double>.filled(size, 0);
    _hasIntrinsic = List<bool>.filled(size, false);
    // Forward-only children permit one reverse pass at load time. A subtree
    // with no known-feature split has fixed extrema for every intrinsic input.
    for (var i = size - 1; i >= 0; i--) {
      if (feature[i] < 0) {
        _minimum[i] = _maximum[i] = probability[i];
      } else {
        _minimum[i] = math.min(_minimum[left[i]], _minimum[right[i]]);
        _maximum[i] = math.max(_maximum[left[i]], _maximum[right[i]]);
        _hasIntrinsic[i] =
            feature[i] < 6 || _hasIntrinsic[left[i]] || _hasIntrinsic[right[i]];
      }
    }
  }
  final List<int> feature, left, right;
  final List<double> threshold, probability;
  late final List<double> _minimum, _maximum;
  late final List<bool> _hasIntrinsic;

  ({double lower, double upper}) bounds(Float32List known) {
    ({double lower, double upper}) visit(int node) {
      final column = feature[node];
      if (!_hasIntrinsic[node] || _minimum[node] == _maximum[node]) {
        return (lower: _minimum[node], upper: _maximum[node]);
      }
      if (column < known.length) {
        return visit(
          known[column] <= threshold[node] ? left[node] : right[node],
        );
      }
      final a = visit(left[node]);
      // The unvisited child cannot enlarge the entire subtree's extrema.
      if (a.lower == _minimum[node] && a.upper == _maximum[node]) return a;
      final b = visit(right[node]);
      return (
        lower: math.min(a.lower, b.lower),
        upper: math.max(a.upper, b.upper),
      );
    }

    return visit(0);
  }
}
