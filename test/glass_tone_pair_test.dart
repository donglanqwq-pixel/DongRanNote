import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/ui/note_menu.dart';
import 'package:material_ui/material_ui.dart';

const _backdrops = <Color>[
  Colors.black,
  Colors.white,
  Color(0xff202632),
  Color(0xff808080),
  Color(0xff547caa),
  Color(0xffbc9176),
  Color(0xffff0000),
  Color(0xff00ff00),
  Color(0xff0000ff),
  Color(0x80547caa),
  Color(0x00547caa),
];

Color _expectedTone(Color color, double progress, Brightness brightness) {
  final t = progress.clamp(0.0, 1.0);
  final target = brightness == Brightness.dark ? .18 : .84;
  double channel(double value) => value + (target - value) * .76 * t;
  return Color.from(
    alpha: color.a,
    red: channel(color.r),
    green: channel(color.g),
    blue: channel(color.b),
  );
}

// The finishing Gaussian removes coarse reconstruction while preserving sigma².
ui.ImageFilter expectedGlassBlur(double sigma) {
  ui.ImageFilter pass(double value) =>
      ui.ImageFilter.blur(sigmaX: value, sigmaY: value);
  if (sigma <= 12) return pass(sigma);
  final finish = ((sigma - 12) / 4).clamp(0.0, 4.0);
  final primary = math.sqrt(sigma * sigma - finish * finish);
  expect(primary * primary + finish * finish, closeTo(sigma * sigma, 1e-9));
  return ui.ImageFilter.compose(outer: pass(finish), inner: pass(primary));
}

ui.ImageFilter _expectedFilter(
  double progress,
  double sigma,
  Brightness brightness,
) {
  final t = progress.clamp(0.0, 1.0);
  final gain = 1 - .76 * t;
  final offset = .76 * t * (brightness == Brightness.dark ? .18 : .84) * 255;
  return ui.ImageFilter.compose(
    outer: ColorFilter.matrix([
      for (var row = 0; row < 3; row++) ...[
        for (var column = 0; column < 3; column++) row == column ? gain : 0,
        0,
        offset,
      ],
      0,
      0,
      0,
      1,
      0,
    ]),
    inner: expectedGlassBlur(sigma * t),
  );
}

double _contrast(Color first, Color second) {
  final a = first.computeLuminance(), b = second.computeLuminance();
  return ((a > b ? a : b) + .05) / ((a > b ? b : a) + .05);
}

void main() {
  for (final brightness in Brightness.values) {
    test('paired tone mapping preserves channels and alpha $brightness', () {
      for (final color in _backdrops) {
        for (final progress in [-1.0, 0.0, .25, .5, .75, 1.0, 2.0]) {
          final actual = NoteGlassSurface.toneMappedColor(
            color,
            progress: progress,
            brightness: brightness,
          );
          final expected = _expectedTone(color, progress, brightness);
          expect(actual.a, color.a);
          expect(actual.r, closeTo(expected.r, 1e-12));
          expect(actual.g, closeTo(expected.g, 1e-12));
          expect(actual.b, closeTo(expected.b, 1e-12));
        }
      }
    });

    test(
      'paired filter composes tone outside sigma times progress $brightness',
      () {
        for (final sigma in [0.0, 12.0, 12.01, 28.0, 30.0, 60.0]) {
          for (final progress in [-1.0, 0.0, .25, .5, .75, 1.0, 2.0]) {
            expect(
              NoteGlassSurface.filterFor(
                progress,
                sigma: sigma,
                brightness: brightness,
              ),
              _expectedFilter(progress, sigma, brightness),
            );
            expect(
              NoteGlassSurface.blurFor(progress),
              expectedGlassBlur(30 * progress.clamp(0.0, 1.0)),
            );
          }
        }
      },
    );

    test('actual background controls lift and compression $brightness', () {
      final target = brightness == Brightness.dark ? .18 : .84;
      for (final progress in [.25, .5, .75, 1.0]) {
        final black = NoteGlassSurface.toneMappedColor(
          Colors.black,
          progress: progress,
          brightness: brightness,
        );
        final white = NoteGlassSurface.toneMappedColor(
          Colors.white,
          progress: progress,
          brightness: brightness,
        );
        expect(black.r, closeTo(.76 * progress * target, 1e-12));
        expect(white.r, closeTo(1 - .76 * progress * (1 - target), 1e-12));
        expect(black.r, greaterThan(0));
        expect(white.r, lessThan(1));
        expect(black.r, lessThan(white.r));
      }
      final foreground = brightness == Brightness.dark
          ? const Color(0xfff4f6fa)
          : const Color(0xff171b23);
      for (final backdrop in _backdrops.where((color) => color.a == 1)) {
        final mapped = NoteGlassSurface.toneMappedColor(
          backdrop,
          brightness: brightness,
        );
        final background = mapped;
        expect(
          background.computeLuminance(),
          brightness == Brightness.dark ? lessThan(.179) : greaterThan(.179),
        );
        expect(_contrast(foreground, background), greaterThanOrEqualTo(4.5));
        expect(
          _contrast(
            Color.alphaBlend(foreground.withValues(alpha: .95), background),
            background,
          ),
          greaterThanOrEqualTo(4.5),
        );
      }
    });
  }

  test('neutral mapping preserves hue and cannot increase HSV saturation', () {
    for (final brightness in Brightness.values) {
      for (final color in _backdrops.where((c) => c.a == 1)) {
        final mapped = NoteGlassSurface.toneMappedColor(
          color,
          brightness: brightness,
        );
        List<double> channels(Color c) => [c.r, c.g, c.b]..sort();
        final before = channels(color), after = channels(mapped);
        final range = before.last - before.first;
        final mappedRange = after.last - after.first;
        if (range > 0) {
          // Equal positive gain on all channels preserves their hue ratios.
          for (final pair in [
            (color.r, mapped.r),
            (color.g, mapped.g),
            (color.b, mapped.b),
          ]) {
            expect(
              (pair.$2 - after.first) / mappedRange,
              closeTo((pair.$1 - before.first) / range, 1e-12),
            );
          }
        }
        final saturation = before.last == 0 ? 0 : range / before.last;
        final mappedSaturation = mappedRange / after.last;
        expect(mappedSaturation, lessThanOrEqualTo(saturation + 1e-12));
      }
    }
  });

  test('paired themes separate material brightness on the same background', () {
    for (final backdrop in _backdrops) {
      for (final progress in [.25, .5, .75, 1.0]) {
        final dark = NoteGlassSurface.toneMappedColor(
          backdrop,
          progress: progress,
        );
        final light = NoteGlassSurface.toneMappedColor(
          backdrop,
          progress: progress,
          brightness: Brightness.light,
        );
        expect(light.r, greaterThanOrEqualTo(dark.r));
        expect(light.g, greaterThanOrEqualTo(dark.g));
        expect(light.b, greaterThanOrEqualTo(dark.b));
        expect(light.computeLuminance(), greaterThan(dark.computeLuminance()));
        expect(
          NoteGlassSurface.filterFor(progress),
          NoteGlassSurface.filterFor(progress, brightness: Brightness.dark),
        );
      }
    }
  });
}
