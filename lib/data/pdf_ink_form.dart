// ignore_for_file: implementation_imports

// Private adapter for the pdf 3.13.1 API locked by pubspec.lock. These
// implementation types are not exported by pdf.dart; keep that dependency here.
import 'dart:math' as math;

import 'package:pdf/pdf.dart' as pdf;
import 'package:pdf/src/pdf/format/array.dart';
import 'package:pdf/src/pdf/obj/formxobject.dart';
import 'package:pdf/src/pdf/obj/graphic_stream.dart';
import 'package:vector_math/vector_math_64.dart' as vm;

/// Decimal encoding applies only at PDF output, never to stored ink samples.
/// With unit nib coordinates in [0, 2], its rotated document-space error is
/// bounded by sqrt(2) * 2.5 * 10^-decimals * max(abs(scaleX), abs(scaleY)).
class PdfInkEncoding {
  PdfInkEncoding(double scaleX, double scaleY)
    : decimals = math.max(scaleX.abs(), scaleY.abs()) <= 1
          ? 3
          : math.max(scaleX.abs(), scaleY.abs()) <= 10
          ? 4
          : 5;

  final int decimals;

  double coordinate(double value) {
    // Preserve the existing PdfNum five-decimal serialization for large scales;
    // do not pre-round it, which could change rounding at a decimal boundary.
    if (decimals == 5) return value;
    final factor = decimals == 3 ? 1000.0 : 10000.0;
    return (value * factor).roundToDouble() / factor;
  }
}

class _InkForm extends PdfFormXObject with PdfGraphicStream {
  _InkForm(
    super.document,
    double width,
    double height, {
    bool isolated = false,
  }) {
    params['/BBox'] = PdfArray.fromNum([0, 0, width, height]);
    isolatedTransparency = isolated;
  }

  @override
  void prepare() {
    // pdf 3.13.1 registers Form names without dictionary-key slashes.
    // Content references already have the slash; normalize resource keys only.
    for (final entry in xObjects.entries.toList()) {
      if (!entry.key.startsWith('/')) {
        xObjects.remove(entry.key);
        xObjects['/${entry.key}'] = entry.value;
      }
    }
    super.prepare();
  }

  pdf.PdfGraphics get graphics => pdf.PdfGraphics(this, buf);
}

/// Document-local reusable vector nib; the form inherits the caller's ink color.
class PdfInkForms {
  PdfInkForms(this.document);
  final pdf.PdfDocument document;
  _InkForm? _ellipse;

  void drawNib(
    pdf.PdfGraphics canvas,
    double x,
    double y,
    double major,
    double minor,
    double cosine,
    double sine, {
    required PdfInkEncoding encoding,
  }) {
    final ellipse = _ellipse ??= _createEllipse();
    canvas.saveContext();
    canvas.setTransform(
      vm.Matrix4.identity()
        ..setEntry(0, 0, encoding.coordinate(major * cosine))
        ..setEntry(1, 0, encoding.coordinate(major * sine))
        ..setEntry(0, 1, encoding.coordinate(-minor * sine))
        ..setEntry(1, 1, encoding.coordinate(minor * cosine))
        ..setEntry(0, 3, encoding.coordinate(x - major * cosine + minor * sine))
        ..setEntry(
          1,
          3,
          encoding.coordinate(y - major * sine - minor * cosine),
        ),
    );
    canvas.drawXObject(ellipse, 0, 0);
    canvas.restoreContext();
  }

  _InkForm _createEllipse() {
    final form = _InkForm(document, 2, 2);
    // Preserve the exact original cubic coefficient, rather than rounding the
    // unit control points to PdfNum.precision before scaling them by nib width.
    const k = .5522847498307936;
    form.buf.putString(
      '1 0 m ${1 + k} 0 2 ${1 - k} 2 1 c '
      '2 ${1 + k} ${1 + k} 2 1 2 c '
      '${1 - k} 2 0 ${1 + k} 0 1 c '
      '0 ${1 - k} ${1 - k} 0 1 0 c h f ',
    );
    return form;
  }

  /// Opaque ink paints directly; translucent ink builds an isolated group so
  /// opacity is applied once, including where the stroke folds over itself.
  void drawLayer(
    pdf.PdfGraphics canvas, {
    required pdf.PdfPage page,
    required double left,
    required double top,
    required double width,
    required double height,
    required double opacity,
    required pdf.PdfColor color,
    required void Function(pdf.PdfGraphics) paint,
  }) {
    if (opacity == 1) {
      canvas.saveContext();
      canvas.setGraphicState(const pdf.PdfGraphicState(opacity: 1));
      canvas.setFillColor(color);
      paint(canvas);
      if (_ellipse != null) {
        page.xObjects.remove(_ellipse!.name);
        page.xObjects['/${_ellipse!.name}'] = _ellipse!;
      }
      canvas.restoreContext();
      return;
    }
    final form = _InkForm(document, width, height, isolated: true);
    final layer = form.graphics;
    layer.setGraphicState(const pdf.PdfGraphicState(opacity: 1));
    layer.setFillColor(color);
    layer.setTransform(vm.Matrix4.translationValues(-left, -top, 0));
    paint(layer);
    canvas.saveContext();
    canvas.setGraphicState(pdf.PdfGraphicState(opacity: opacity));
    canvas.drawXObject(form, left, top);
    page.xObjects.remove(form.name);
    page.xObjects['/${form.name}'] = form;
    canvas.restoreContext();
  }
}
