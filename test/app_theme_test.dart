import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/ui/app_theme.dart';

double contrast(Color a, Color b) {
  final x = a.computeLuminance();
  final y = b.computeLuminance();
  return x > y ? (x + 0.05) / (y + 0.05) : (y + 0.05) / (x + 0.05);
}

void main() {
  test('invalid settings and green seeds use neutral default', () {
    for (final value in [null, true, -1, 0x100000000, 'invalid', '#00ff00', '008800', 0xff00aa00]) {
      expect(parseThemeSeed(value), defaultThemeSeed);
    }
    expect(parseThemeSeed('#6655aa'), const Color(0xff6655aa));
    expect(parseThemeSeed(0x004466cc), const Color(0xff4466cc));
  });

  test('primary and secondary tones remain in the selected hue family', () {
    final theme = buildNoteTheme(Brightness.light, seed: '#6655aa');
    final primary = HSLColor.fromColor(theme.colorScheme.primary);
    final secondary = HSLColor.fromColor(theme.colorScheme.secondary);
    expect((primary.hue - secondary.hue).abs(), lessThan(3));
    expect(secondary.saturation, lessThan(primary.saturation));
  });

  test('no green UI roles for supported presets, light or dark', () {
    for (final seed in [null, '#6655aa', '#204bcc', '#ae4058', '#96613b', '#00ff00']) {
      for (final brightness in Brightness.values) {
        final s = buildNoteTheme(brightness, seed: seed).colorScheme;
        for (final color in [s.primary, s.secondary, s.tertiary, s.primaryContainer,
          s.secondaryContainer, s.tertiaryContainer, s.primaryFixed, s.primaryFixedDim,
          s.secondaryFixed, s.tertiaryFixed, s.surface, s.surfaceDim, s.surfaceBright,
          s.surfaceContainer, s.surfaceContainerLow, s.surfaceContainerHigh,
          s.surfaceContainerHighest, s.outline, s.outlineVariant, s.inversePrimary]) {
          expect(isForbiddenThemeGreen(color), false, reason: '$seed $brightness $color');
        }
      }
    }
  });

  test('foreground contrasts with primary, secondary and containers', () {
    for (final seed in [null, '#6655aa', '#204bcc', '#ae4058', '#96613b']) {
      for (final brightness in Brightness.values) {
        final s = buildNoteTheme(brightness, seed: seed).colorScheme;
        expect(contrast(s.primary, s.onPrimary), greaterThanOrEqualTo(4.5));
        expect(contrast(s.secondary, s.onSecondary), greaterThanOrEqualTo(4.5));
        expect(contrast(s.primaryContainer, s.onPrimaryContainer), greaterThanOrEqualTo(4.5));
        expect(contrast(s.surface, s.onSurface), greaterThanOrEqualTo(4.5));
      }
    }
  });

  test('every target platform defines a page transition', () {
    final builders = buildNoteTheme(Brightness.light).pageTransitionsTheme.builders;
    for (final platform in TargetPlatform.values) {
      expect(builders.containsKey(platform), true);
    }
  });
}
