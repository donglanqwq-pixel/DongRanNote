import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/image_placement.dart';

void main() {
  const page = Rect.fromLTWH(0, 0, 600, 800);
  const batch = [Size(480, 270), Size(250, 500), Size(450, 450)];
  void expectGroup(List<Rect> positions, {Rect? outside}) {
    expect(positions, hasLength(batch.length));
    for (var i = 0; i < positions.length; i++) {
      final r = positions[i];
      expect(r.isEmpty, isFalse);
      expect(page.contains(r.topLeft), isTrue);
      expect(page.contains(r.bottomRight), isTrue);
      expect(r.width / r.height, closeTo(batch[i].aspectRatio, 1e-8));
      expect(r.width, lessThanOrEqualTo(batch[i].width));
      expect(r.height, lessThanOrEqualTo(batch[i].height));
      if (outside != null) expect(r.overlaps(outside), isFalse);
      expect(positions.take(i).any(r.overlaps), isFalse);
    }
  }

  test('batch fits the visible area and keeps all items separate', () {
    final view = Rect.fromLTWH(70, 180, 400, 410);
    final positions = initialImageBatchRects(batch, view);
    expectGroup(positions);
    expect(
      positions.every(
        (p) => view.contains(p.topLeft) && view.contains(p.bottomRight),
      ),
      isTrue,
    );
  });

  test('batch avoids a replacement in the best free strip', () {
    const replacement = Rect.fromLTWH(110, 50, 390, 500);
    expectGroup(
      initialImageBatchRects(batch, page, replacement: replacement),
      outside: replacement,
    );
  });

  test('full-page replacement stays visible around a compact corner group', () {
    final positions = initialImageBatchRects(batch, page, replacement: page);
    expectGroup(positions);
    expect(positions.every((r) => r.left >= 360 && r.bottom <= 320), isTrue);
  });

  test('drop anchors and batch offsets stay inside all four page edges', () {
    const page = Size(600, 800), image = Size(420, 560);
    for (final anchor in [
      const Offset(-20, -20),
      const Offset(599, 0),
      const Offset(0, 799),
      const Offset(599, 799),
    ]) {
      for (var index = 0; index < 8; index++) {
        final point = initialImagePosition(
          anchor + Offset(index * 16.0, index * 16.0),
          image,
          page,
        );
        expect(point.dx, inInclusiveRange(0.0, 180.0));
        expect(point.dy, inInclusiveRange(0.0, 240.0));
        expect(point.dx + image.width, lessThanOrEqualTo(page.width));
        expect(point.dy + image.height, lessThanOrEqualTo(page.height));
      }
    }
    expect(
      initialImagePosition(const Offset(30, 40), image, page),
      const Offset(30, 40),
    );
  });
  test(
    'initial image fits tall and wide viewports at varied zoom and rotation',
    () {
      for (final source in [const Size(4000, 300), const Size(200, 4000)]) {
        for (final view in [const Size(390, 700), const Size(900, 350)]) {
          for (final zoom in [.25, 1.0, 4.0]) {
            for (final angle in [0.0, .7, math.pi / 2]) {
              final size = initialImageSize(
                aspectSize: source,
                viewportSize: view,
                pageSize: const Size(1000, 1400),
                scale: zoom,
                rotation: angle,
              );
              expect(
                size.width / size.height,
                closeTo(source.width / source.height, 1e-8),
              );
              final c = math.cos(angle).abs(), s = math.sin(angle).abs();
              expect(
                (size.width * c + size.height * s) * zoom,
                lessThanOrEqualTo(view.width * .7 + 1e-8),
              );
              expect(
                (size.width * s + size.height * c) * zoom,
                lessThanOrEqualTo(view.height * .7 + 1e-8),
              );
              expect(size.width, lessThanOrEqualTo(900.0 + 1e-8));
              expect(size.height, lessThanOrEqualTo(1260.0 + 1e-8));
            }
          }
        }
      }
    },
  );
  test(
    'same image aspect uses same display size regardless of source pixels',
    () {
      Size fit(Size source) => initialImageSize(
        aspectSize: source,
        viewportSize: const Size(600, 800),
        pageSize: const Size(1000, 1400),
        scale: 2,
        rotation: 0,
      );
      expect(fit(const Size(40, 30)), fit(const Size(4000, 3000)));
    },
  );
  test('unlaid-out viewport leaves existing geometry untouched', () {
    expect(
      initialImageSize(
        aspectSize: const Size(420, 600),
        viewportSize: Size.zero,
        pageSize: const Size(1000, 1400),
        scale: 1,
        rotation: 0,
      ),
      const Size(420, 600),
    );
  });
}
