import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/pdf_viewport_tiles.dart';

void main() {
  const full = Rect.fromLTWH(0, 0, 1, 1);
  const generousBudget = 64 * 1024 * 1024;

  List<PdfTileRegion> plan({
    Size size = const Size(2048, 2048),
    Rect crop = full,
    Rect visible = const Rect.fromLTWH(100, 100, 1100, 1100),
    double scale = 1,
    int budget = generousBudget,
  }) => pdfViewportTiles(
    pageSize: size,
    crop: crop,
    visible: visible,
    pixelScale: scale,
    byteBudget: budget,
  );

  String key(PdfTileRegion tile) =>
      '${tile.fullWidth}:${tile.fullHeight}:${tile.x}:${tile.y}:'
      '${tile.width}:${tile.height}';

  test('panning within the source grid reuses tiles and their placement', () {
    final before = plan(visible: const Rect.fromLTWH(10, 10, 800, 800));
    final after = plan(visible: const Rect.fromLTWH(30, 30, 800, 800));
    expect(before.map(key).toSet(), after.map(key).toSet());
    final previous = {for (final tile in before) key(tile): tile};
    for (final tile in after) {
      expect(tile.destination, previous[key(tile)]!.destination);
      expect(tile.clip, previous[key(tile)]!.clip);
    }
    expect(
      before.every((tile) => tile.width <= 516 && tile.height <= 516),
      isTrue,
    );
  });

  test('cropped PDF coordinates map to paper and preserve the gutter', () {
    final tiles = plan(
      size: const Size(512, 512),
      crop: const Rect.fromLTWH(.25, .25, .5, .5),
      visible: const Rect.fromLTWH(0, 0, 512, 512),
    );
    expect(tiles, hasLength(4));
    final topLeft = tiles.firstWhere((tile) => tile.x < 512 && tile.y < 512);
    expect(topLeft.fullWidth, 1024);
    expect(topLeft.fullHeight, 1024);
    expect(topLeft.clip, const Rect.fromLTWH(0, 0, 256, 256));
    expect(topLeft.destination, const Rect.fromLTRB(-256, -256, 258, 258));
  });

  test('page edges clamp source pixels and clip, not the cached viewport', () {
    final tiles = plan(
      size: const Size(1024, 1024),
      visible: const Rect.fromLTWH(-20, -20, 40, 40),
    );
    expect(tiles, hasLength(1));
    final tile = tiles.single;
    expect(tile.x, 0);
    expect(tile.y, 0);
    expect(tile.width, 514);
    expect(tile.clip, const Rect.fromLTWH(0, 0, 512, 512));
    expect(tile.destination, const Rect.fromLTWH(0, 0, 514, 514));
    expect(plan(visible: const Rect.fromLTWH(3000, 0, 50, 50)), isEmpty);
  });

  test('only visible core tiles are selected with the center first', () {
    final tiles = plan(visible: const Rect.fromLTWH(500, 500, 600, 600));
    expect(tiles, hasLength(9));
    expect(tiles.first.clip, const Rect.fromLTWH(512, 512, 512, 512));
    final aligned = plan(visible: const Rect.fromLTWH(512, 512, 512, 512));
    expect(aligned, hasLength(1));
  });

  test('aggregate budget includes gutters and lowers the entire grid', () {
    final high = plan();
    final tiles = plan(budget: 700000);
    expect(
      tiles.fold<int>(0, (sum, tile) => sum + tile.bytes),
      lessThanOrEqualTo(700000),
    );
    expect(tiles.first.fullWidth, lessThan(high.first.fullWidth));
    expect(tiles.map((tile) => tile.fullWidth).toSet(), hasLength(1));
    expect(tiles.map((tile) => tile.fullHeight).toSet(), hasLength(1));
  });

  test('tiny budgets, huge pages and tiny crops terminate within budget', () {
    for (final budget in [4, 16, 1024]) {
      final tiles = plan(
        size: const Size(1e100, 1e100),
        crop: const Rect.fromLTWH(0, 0, 1e-100, 1e-100),
        visible: const Rect.fromLTWH(0, 0, 1e100, 1e100),
        scale: 1e100,
        budget: budget,
      );
      expect(tiles, isNotEmpty);
      expect(
        tiles.fold<int>(0, (sum, tile) => sum + tile.bytes),
        lessThanOrEqualTo(budget),
      );
      expect(tiles.every((tile) => tile.destination.width.isFinite), isTrue);
    }
    expect(plan(budget: 3), isEmpty);
  });

  test('normalizes crop and rejects invalid geometry', () {
    expect(
      plan(crop: const Rect.fromLTRB(-1, -1, 2, 2)).map(key).toList(),
      plan().map(key).toList(),
    );
    expect(plan(crop: Rect.zero), isEmpty);
    expect(plan(size: Size.zero), isEmpty);
    expect(plan(scale: double.nan), isEmpty);
    expect(plan(scale: 0), isEmpty);
    expect(
      plan(visible: const Rect.fromLTRB(0, 0, double.infinity, 1)),
      isEmpty,
    );
  });
}
