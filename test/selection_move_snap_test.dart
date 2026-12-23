import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/ui/selection_move_snap.dart';

void main() {
  Offset move(SelectionMoveSnap snap, double x, int ms, {double scale = 1}) =>
      snap.update(
        delta: Offset(x / scale, 0),
        center: const Offset(48, 48),
        scale: scale,
        time: Duration(milliseconds: ms),
      );

  test('slow fine movement acquires grid with axis hysteresis', () {
    final snap = SelectionMoveSnap()..begin(Duration.zero);
    expect(move(snap, 2, 50).dx, 2);
    expect(move(snap, 4, 100).dx, 0);
    expect(move(snap, 7, 160).dx, 0);
    expect(move(snap, 9, 220).dx, 0);
    expect(move(snap, 11, 280).dx, 11);
  });

  test('fast travel stays unsnapped at every grid crossing', () {
    final snap = SelectionMoveSnap()..begin(Duration.zero);
    for (var i = 1; i <= 20; i++) {
      expect(move(snap, i * 23, i * 16).dx, i * 23);
    }
  });

  test('fast release preserves correction then smoothly sheds it', () {
    final snap = SelectionMoveSnap()..begin(Duration.zero);
    move(snap, 2, 50);
    expect(move(snap, 4, 100).dx, 0);
    expect(move(snap, 40, 120).dx, 36);
    final next = move(snap, 52, 140).dx;
    expect(next, closeTo(50, 1e-9));
    expect(move(snap, 76, 160).dx, 76);
  });

  test('speed hysteresis keeps fine mode between entry and exit speeds', () {
    final snap = SelectionMoveSnap()..begin(Duration.zero);
    move(snap, 2, 50);
    move(snap, 4, 100);
    move(snap, 14, 200);
    expect(move(snap, 24, 300).dx, 24);
    expect(move(snap, 34, 400).dx, 24);
  });

  test('fast travel can settle into a new low speed fine adjustment', () {
    final snap = SelectionMoveSnap()..begin(Duration.zero);
    move(snap, 47, 20);
    move(snap, 48, 100);
    move(snap, 49, 180);
    expect(move(snap, 50, 260).dx, 48);
  });

  test('screen thresholds and release offsets agree across zoom levels', () {
    for (final scale in [.5, 1.0, 4.0]) {
      final snap = SelectionMoveSnap()..begin(Duration.zero);
      move(snap, 2, 50, scale: scale);
      expect(move(snap, 4, 100, scale: scale).dx * scale, 0);
      expect(move(snap, 7, 160, scale: scale).dx * scale, 0);
      expect(move(snap, 40, 180, scale: scale).dx * scale, 33);
    }
  });

  test('reset and a fresh begin discard the earlier gesture offset', () {
    final snap = SelectionMoveSnap()..begin(Duration.zero);
    move(snap, 2, 50);
    move(snap, 4, 100);
    snap.reset();
    expect(move(snap, 4, 120).dx, 4);
    snap.begin(const Duration(milliseconds: 200));
    expect(move(snap, 23, 216).dx, 23);
  });

  test('repeated timestamps do not manufacture low speed intent', () {
    final snap = SelectionMoveSnap()..begin(Duration.zero);
    for (var i = 1; i <= 20; i++) {
      expect(move(snap, i.toDouble(), 0).dx, i);
    }
  });
}
