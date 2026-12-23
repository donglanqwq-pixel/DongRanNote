import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/adaptive_eraser.dart';
import 'package:lightweight_notes/data/library_repository.dart';

void main() {
  test('setting survives repository reopen', () async {
    final store = MemoryKeyValueStore();
    final first = await LibraryRepository.open(store: store);
    await first.saveSettings({
      'adaptiveEraser': true,
      'eraserMaxMultiplier': 4.0,
    });
    await first.close();
    final second = await LibraryRepository.open(store: store);
    expect(second.settings['adaptiveEraser'], true);
    expect(eraserMaxMultiplier(second.settings), 4);
    await second.close();
  });
  test(
    'selected caps bound actual scrub radius without altering normal motion',
    () {
      for (final cap in eraserMaxMultipliers) {
        final detector = AdaptiveEraser();
        for (var i = 0; i < 55; i++) {
          detector.add(
            Offset(i.isEven ? 0 : 30, 0),
            Duration(milliseconds: i * 25),
            maximum: cap,
          );
          expect(detector.multiplier, inInclusiveRange(1, cap));
        }
        expect(detector.multiplier, cap);
      }
      expect(
        () => validateSettings({'eraserMaxMultiplier': 500}),
        throwsFormatException,
      );
    },
  );
  test('bounded detector processes 100000 samples', () {
    final detector = AdaptiveEraser();
    final watch = Stopwatch()..start();
    for (var i = 0; i < 100000; i++) {
      detector.add(
        Offset(i.isEven ? 0 : 24, 0),
        Duration(milliseconds: i * 20),
      );
    }
    watch.stop();
    expect(detector.multiplier, inInclusiveRange(1, 2.5));
    // Broad regression guard, not an iPad timing claim.
    expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
  });
  test('straight fast motion and small tremor keep base radius', () {
    for (final tremor in [false, true]) {
      final detector = AdaptiveEraser();
      for (var i = 0; i < 1000; i++) {
        detector.add(
          Offset(tremor ? (i.isEven ? 2 : -2) : i * 15, 0),
          Duration(milliseconds: i * 16),
        );
        expect(detector.multiplier, 1);
      }
    }
  });
  test('repeated substantial fast reversals ramp, cap, and reset', () {
    final detector = AdaptiveEraser();
    for (var i = 0; i < 30; i++) {
      detector.add(
        Offset(i.isEven ? 0 : 24, 0),
        Duration(milliseconds: i * 50),
      );
      expect(detector.multiplier, inInclusiveRange(1, 2.5));
      if (i < 4) expect(detector.multiplier, 1);
    }
    expect(detector.multiplier, 2.5);
    detector.add(const Offset(0, 0), const Duration(seconds: 3));
    expect(detector.multiplier, 1);
    detector.reset();
    expect(detector.multiplier, 1);
  });
  test('slow reversals do not trigger; old timestamps ignored', () {
    final detector = AdaptiveEraser();
    for (var i = 0; i < 30; i++) {
      detector.add(
        Offset(i.isEven ? 0 : 24, 0),
        Duration(milliseconds: i * 200),
      );
    }
    expect(detector.multiplier, 1);
    detector.add(const Offset(200, 0), Duration.zero);
    expect(detector.multiplier, 1);
  });
  test('setting persists in validated settings map, rejects wrong type', () {
    validateSettings({'adaptiveEraser': true});
    validateSettings({'adaptiveEraser': false});
    expect(
      () => validateSettings({'adaptiveEraser': 'true'}),
      throwsFormatException,
    );
  });
}
