import 'dart:math' as math;
import 'dart:ui';

/// Exact broad phase for the eraser polyline. Each original segment, including
/// its final degenerate segment, retains its original ordinal. This does not
/// simplify/resample geometry or alter the capsule narrow phase.
class EraserSegmentIndex {
  EraserSegmentIndex(List<Offset> path)
      : _boxes = [
          for (var i = 0; i < path.length; i++)
            Rect.fromPoints(path[i], path[math.min(i + 1, path.length - 1)])
                .inflate(0.0001),
        ] {
    if (_boxes.length >= 32 &&
        _boxes.every((b) => b.left.isFinite && b.top.isFinite &&
            b.right.isFinite && b.bottom.isFinite)) {
      _root = _build(List.generate(_boxes.length, (i) => i));
    }
  }

  final List<Rect> _boxes;
  _SegmentNode? _root;

  _SegmentNode _build(List<int> ids) {
    var bounds = _boxes[ids.first];
    for (final id in ids.skip(1)) {
      bounds = bounds.expandToInclude(_boxes[id]);
    }
    if (ids.length <= 8) return _SegmentNode(bounds, ids: ids);
    final horizontal = bounds.width >= bounds.height;
    ids.sort((a, b) {
      final ac = _boxes[a].center, bc = _boxes[b].center;
      final order = (horizontal ? ac.dx : ac.dy)
          .compareTo(horizontal ? bc.dx : bc.dy);
      return order == 0 ? a.compareTo(b) : order;
    });
    final mid = ids.length ~/ 2;
    return _SegmentNode(bounds,
        left: _build(ids.sublist(0, mid)),
        right: _build(ids.sublist(mid)));
  }

  /// Same strict Rect.overlaps predicate as the previous exhaustive scan.
  /// Original order avoids changing floating-point interval merge tie order.
  List<int> query(Rect region) {
    final result = <int>[];
    // Stop unproductive tree walks after a small fraction of a full scan.
    var remainingChecks = math.max(32, _boxes.length ~/ 16);
    var abandoned = false;
    void visit(_SegmentNode node) {
      if (abandoned) return;
      if (--remainingChecks < 0) {
        abandoned = true;
        return;
      }
      if (!region.overlaps(node.bounds)) return;
      if (node.ids != null) {
        for (final id in node.ids!) {
          remainingChecks--;
          if (region.overlaps(_boxes[id])) result.add(id);
        }
      } else {
        visit(node.left!);
        visit(node.right!);
      }
    }

    if (_root == null || !region.left.isFinite || !region.top.isFinite ||
        !region.right.isFinite || !region.bottom.isFinite) {
      for (var i = 0; i < _boxes.length; i++) {
        if (region.overlaps(_boxes[i])) result.add(i);
      }
    } else {
      final bounds = _root!.bounds;
      // Strict containment also handles zero-width boxes at huge coordinates
      // where the small inflation can round away.
      if (region.left < bounds.left && region.top < bounds.top &&
          region.right > bounds.right && region.bottom > bounds.bottom) {
        return List.generate(_boxes.length, (i) => i);
      }
      visit(_root!);
      // Dense queries should not pay O(n log n) just to restore path order.
      // A fresh linear scan retains the same predicate and bounds this cost.
      if (abandoned || result.length > _boxes.length ~/ 4) {
        result.clear();
        for (var i = 0; i < _boxes.length; i++) {
          if (region.overlaps(_boxes[i])) result.add(i);
        }
      } else {
        result.sort();
      }
    }
    return result;
  }
}

class _SegmentNode {
  _SegmentNode(this.bounds, {this.ids, this.left, this.right});
  final Rect bounds;
  final List<int>? ids;
  final _SegmentNode? left;
  final _SegmentNode? right;
}
