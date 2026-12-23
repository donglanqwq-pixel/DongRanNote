import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/pdf_display_resolution.dart';

void main() {
  test('PDF screen demand accounts for zoom, DPR and crop', () {
    int demand(double scale, double dpr, Rect crop) => pdfDisplayPixels(
      pageSize: const Size(600, 800),
      crop: crop,
      scale: scale,
      devicePixelRatio: dpr,
    );
    const full = Rect.fromLTWH(0, 0, 1, 1);
    expect(demand(1, 1, full), 1024);
    expect(demand(2, 2, full), 4096);
    expect(demand(2, 2, const Rect.fromLTWH(0, 0, .5, .5)), 8192);
    expect(demand(100, 3, full), 8192);
    expect(demand(double.nan, 1, full), 1600);
  });
}
