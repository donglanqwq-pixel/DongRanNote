import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/image_display_resolution.dart';
import 'package:lightweight_notes/core/models.dart';

void main() {
  test('zoom, DPR, nonuniform scale and crop all affect pixel demand', () {
    final demand = imageDisplayPixelDemand(
      width: 400,
      height: 200,
      scaleX: 2,
      scaleY: -3,
      cropWidth: .5,
      cropHeight: .25,
      viewportScale: 2,
      devicePixelRatio: 2,
    );
    expect(demand, (width: 6400.0, height: 9600.0));
  });
  test('decoding uses source aspect rather than screen longest edge', () {
    expect(
      imageDecodeLongEdge(
        demand: (width: 500.0, height: 1000.0),
        sourceWidth: 4000,
        sourceHeight: 1000,
      ),
      4000,
    );
  });
  test('shared assets merge both axes before decode planning', () {
    expect(
      mergeImagePixelDemand(
        (width: 100.0, height: 900.0),
        (width: 800.0, height: 200.0),
      ),
      (width: 800.0, height: 900.0),
    );
  });
  test('viewport admits paper media and visible objects only', () {
    final page = NotePage(
      id: 'start',
      width: 400,
      height: 800,
      background: const PageBackground(
        kind: BackgroundKind.image,
        assetId: 'shared',
      ),
      objects: [
        NoteObject(
          id: 'visible',
          type: ObjectType.image,
          assetId: 'shared',
          position: const Offset(0, 140),
          width: 160,
          height: 40,
          crop: const Rect.fromLTWH(0, 0, .25, 1),
        ),
        NoteObject(
          id: 'below',
          type: ObjectType.image,
          assetId: 'later',
          position: const Offset(0, 600),
        ),
      ],
    );
    expect(
      pageImagePixelDemands(page, const Rect.fromLTWH(0, 0, 400, 150), .5, 1),
      {'shared': (width: 384.0, height: 512.0)},
    );
  });
  test('buckets are stable, bounded and never upscale original pixels', () {
    for (final value in [600.0, 610.0, 900.0]) {
      expect(
        imageDecodeLongEdge(
          demand: (width: value, height: value),
          sourceWidth: 5000,
          sourceHeight: 5000,
        ),
        1024,
      );
    }
    expect(
      imageDecodeLongEdge(
        demand: (width: 10000.0, height: 10000.0),
        sourceWidth: 100,
        sourceHeight: 200,
      ),
      200,
    );
    expect(
      imageDecodeLongEdge(
        demand: (width: 10000.0, height: 10000.0),
        sourceWidth: 20000,
        sourceHeight: 20000,
      ),
      8192,
    );
  });
  test('invalid crop cannot generate an unbounded decode request', () {
    expect(
      () => imageDisplayPixelDemand(
        width: 100,
        height: 100,
        cropWidth: 0,
        viewportScale: 1,
        devicePixelRatio: 2,
      ),
      throwsArgumentError,
    );
  });
}
