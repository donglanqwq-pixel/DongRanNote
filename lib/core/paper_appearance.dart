import 'dart:math' as math;
import 'dart:ui';

import 'models.dart';

enum PdfLightness { original, inverted, light, dark }

/// HSL lightness only: hue, saturation and alpha stay unchanged. In particular
/// this is not RGB inversion, which would exchange complementary colours.
int withPaperLightness(int argb, double lightness) {
  final r = ((argb >> 16) & 255) / 255,
      g = ((argb >> 8) & 255) / 255,
      b = (argb & 255) / 255;
  final low = math.min(r, math.min(g, b)), high = math.max(r, math.max(g, b));
  final old = (low + high) / 2, delta = high - low;
  final denominator = 1 - (2 * old - 1).abs();
  final saturation = denominator <= 1e-12 ? 0.0 : delta / denominator;
  final next = lightness.clamp(0.0, 1.0);
  final nextDelta = saturation * (1 - (2 * next - 1).abs());
  final nextLow = next - nextDelta / 2;
  int channel(double value) =>
      ((delta <= 1e-12 ? next : (value - low) * nextDelta / delta + nextLow) *
              255)
          .round()
          .clamp(0, 255);
  return (argb & 0xff000000) |
      (channel(r) << 16) |
      (channel(g) << 8) |
      channel(b);
}

double paperLightness(int argb) {
  final r = (argb >> 16) & 255, g = (argb >> 8) & 255, b = argb & 255;
  return (math.max(r, math.max(g, b)) + math.min(r, math.min(g, b))) / 510;
}

int invertPaperLightness(int argb) =>
    withPaperLightness(argb, 1 - paperLightness(argb));

int paperDisplayColor(PageBackground background, {PaperTheme? theme}) {
  final mode = theme ?? background.theme;
  var color = background.color;
  if (background.kind == BackgroundKind.pdf &&
      background.pdfBrightnessInverted &&
      theme == null) {
    color = invertPaperLightness(color);
  }
  final lightness = paperLightness(color);
  final channels = [(color >> 16) & 255, (color >> 8) & 255, color & 255];
  final nearlyNeutral =
      channels.reduce(math.max) - channels.reduce(math.min) <= 16;
  // Near-white paper can have mathematically high HSL saturation despite an
  // imperceptible tint. Pair it with winter grey rather than amplifying that
  // tint into an olive sheet. Editable ink uses the strict HSL-only path below.
  if (nearlyNeutral && mode == PaperTheme.dark && lightness >= .5) {
    return (color & 0xff000000) | 0x00252831;
  }
  if (nearlyNeutral && mode == PaperTheme.light && lightness < .5) {
    return (color & 0xff000000) | 0x00fffefa;
  }
  return switch (mode) {
    PaperTheme.original => color,
    PaperTheme.light =>
      lightness >= .5
          ? color
          : withPaperLightness(color, (1 - lightness).clamp(.9, .98)),
    PaperTheme.dark =>
      lightness < .5
          ? color
          : withPaperLightness(color, (1 - lightness).clamp(.08, .18)),
  };
}

/// Readability uses the composited colour; opacity itself is never changed.
/// If low opacity makes the requested contrast impossible, use the best endpoint.
int readablePaperInk(
  int argb,
  int paper, {
  double opacity = 1,
  double contrast = 4.5,
}) {
  // A dense page commonly repeats the same pen colour thousands of times.
  // Reuse only this pure numeric result, never a paper/object or image handle.
  if (!opacity.isFinite || !contrast.isFinite) {
    return _readablePaperInk(argb, paper, opacity: opacity, contrast: contrast);
  }
  final key = (argb, paper, opacity, contrast);
  final previous = _readableInkColors[key];
  if (previous != null) return previous;
  final color = _readablePaperInk(
    argb,
    paper,
    opacity: opacity,
    contrast: contrast,
  );
  if (_readableInkColors.length == 256) {
    _readableInkColors.remove(_readableInkColors.keys.first);
  }
  _readableInkColors[key] = color;
  return color;
}

final _readableInkColors = <(int, int, double, double), int>{};

int _readablePaperInk(
  int argb,
  int paper, {
  required double opacity,
  required double contrast,
}) {
  final background = Color(paper);
  final alpha = (((argb >> 24) & 255) / 255 * opacity).clamp(0.0, 1.0);
  if (alpha == 0) return argb;
  double ratio(int color) {
    final blended = Color.alphaBlend(
      Color(color).withValues(alpha: alpha),
      background,
    );
    final a = blended.computeLuminance(), b = background.computeLuminance();
    return (math.max(a, b) + .05) / (math.min(a, b) + .05);
  }

  if (ratio(argb) >= contrast) return argb;
  final end = background.computeLuminance() > .179 ? 0.0 : 1.0;
  final best = withPaperLightness(argb, end);
  if (ratio(best) < contrast) return best;
  var lo = 0.0, hi = 1.0;
  final start = paperLightness(argb);
  for (var i = 0; i < 16; i++) {
    final t = (lo + hi) / 2;
    if (ratio(withPaperLightness(argb, start + (end - start) * t)) >=
        contrast) {
      hi = t;
    } else {
      lo = t;
    }
  }
  return withPaperLightness(argb, start + (end - start) * hi);
}

class PaperRenderOptions {
  const PaperRenderOptions({
    this.theme = PaperTheme.original,
    this.adaptInkLightness = true,
    this.adjustPdfBackground = false,
  });

  /// original follows the note's presentation rather than stripping its theme.
  final PaperTheme theme;
  final bool adaptInkLightness, adjustPdfBackground;

  PaperTheme effectiveTheme(PageBackground background) =>
      theme == PaperTheme.original ? background.theme : theme;
  PdfLightness pdfLightness(PageBackground background) =>
      adjustPdfBackground && theme != PaperTheme.original
      ? (theme == PaperTheme.dark ? PdfLightness.dark : PdfLightness.light)
      : (background.pdfBrightnessInverted
            ? PdfLightness.inverted
            : PdfLightness.original);
  int paperColor(PageBackground background) => paperDisplayColor(
    background,
    theme:
        theme == PaperTheme.original ||
            background.kind == BackgroundKind.image ||
            (background.kind == BackgroundKind.pdf && !adjustPdfBackground)
        ? null
        : theme,
  );

  int inkColor(
    int color,
    PageBackground background, {
    double opacity = 1,
    bool highlighter = false,
  }) {
    if (!adaptInkLightness || background.kind == BackgroundKind.image) {
      return color;
    }
    if (background.kind == BackgroundKind.pdf) {
      // A PDF may already have dark paper. A manual reversal is symmetric,
      // without guessing its substrate from the fallback background colour.
      if (pdfLightness(background) == PdfLightness.inverted) {
        return invertPaperLightness(color);
      }
      if (pdfLightness(background) == PdfLightness.original) return color;
    } else if (effectiveTheme(background) == PaperTheme.original) {
      return color;
    }
    return readablePaperInk(
      color,
      paperColor(background),
      opacity: opacity,
      contrast: highlighter ? 1.3 : 4.5,
    );
  }
}

final _paperObjectViews = Expando<({int color, int? fill, NoteObject view})>();
final _paperBrushViews = Expando<({Object signature, BrushPreset view})>();

BrushPreset paperAppearanceBrush(BrushPreset brush, PageBackground background) {
  final signature = (
    background.kind,
    background.color,
    background.theme,
    background.pdfBrightnessInverted,
  );
  final previous = _paperBrushViews[brush];
  if (previous != null && previous.signature == signature) return previous.view;
  final color = const PaperRenderOptions().inkColor(
    brush.color,
    background,
    opacity: brush.opacity,
    highlighter: brush.kind == BrushKind.highlighter,
  );
  final view = color == brush.color ? brush : brush.copyWith(color: color);
  _paperBrushViews[brush] = (signature: signature, view: view);
  return view;
}

NoteObject paperAppearanceObject(
  NoteObject object,
  PageBackground background, [
  PaperRenderOptions options = const PaperRenderOptions(),
]) {
  if (object.type == ObjectType.image) return object;
  final color = options.inkColor(
    object.color,
    background,
    opacity: object.opacity,
    highlighter: object.brush == BrushKind.highlighter,
  );
  final fill = object.fillColor == null
      ? null
      : options.inkColor(
          object.fillColor!,
          background,
          opacity: object.opacity,
          highlighter: object.brush == BrushKind.highlighter,
        );
  if (color == object.color && fill == object.fillColor) return object;
  final previous = _paperObjectViews[object];
  if (previous != null && previous.color == color && previous.fill == fill) {
    return previous.view;
  }
  final view = object.copyWith(color: color, fillColor: fill);
  _paperObjectViews[object] = (color: color, fill: fill, view: view);
  return view;
}
