import 'dart:ui' as ui;

import 'package:val_latex_flutter/val_latex_flutter.dart' as tex;

typedef FormulaKey = (String, bool);
typedef PackedFormulas = Map<FormulaKey, List<Object?>>;

const formulaInk = ui.Color(0xff202a36);

/// Measurements in em are independent of the viewport, zoom and pixel ratio.
/// The vector recording is created only if the formula actually becomes visible.
class FormulaCache {
  final _entries = <FormulaKey, _Formula>{};
  PackedFormulas pack() => {
    for (final e in _entries.entries) e.key: tex.encodeLayout(e.value.layout),
  };

  void adopt(PackedFormulas packed) {
    for (final e in packed.entries) {
      if (_entries.containsKey(e.key)) continue;
      final layout = tex.decodeLayout(e.value, [
        tex.MathFont.latinModern,
        tex.MathFont.stixTwo,
      ]);
      _insert(e.key, _Formula(layout));
    }
  }

  Future<void> preload(Set<FormulaKey> keys) => tex.MathPainter.preloadFontsOf(
    keys.expand((k) => _get(k.$1, k.$2).layout.items),
  );
  late final _painter = tex.MathPainter(tex.ParagraphTextShaper());
  int _weight = 0;
  int layouts = 0;
  int recordings = 0;

  _Formula _get(String source, bool display) {
    final key = (source, display);
    var entry = _entries.remove(key);
    if (entry == null) {
      final layout = tex.layoutFormula(
        tex.parseLatex(source),
        options: tex.LayoutOptions(displayMode: display),
      );
      layouts++;
      entry = _Formula(layout);
      _insert(key, entry);
    } else {
      _entries[key] = entry;
    }
    return entry;
  }

  void _insert(FormulaKey key, _Formula entry) {
    _weight += entry.weight;
    while (_entries.isNotEmpty && (_entries.length >= 384 || _weight > 24000)) {
      final victim = _entries.remove(_entries.keys.first)!;
      _weight -= victim.weight;
      victim.picture?.dispose();
    }
    _entries[key] = entry;
  }

  tex.MathLayout measure(String source, bool display) =>
      _get(source, display).layout;

  void paint(
    ui.Canvas canvas,
    String source,
    bool display,
    double size,
    ui.Offset baseline,
  ) {
    final item = _get(source, display);
    if (item.picture == null) {
      final recorder = ui.PictureRecorder();
      _painter.paint(
        ui.Canvas(recorder),
        ui.Offset.zero,
        item.layout.items,
        fontSize: 16,
        color: formulaInk,
      );
      item.picture = recorder.endRecording();
      recordings++;
    }
    canvas.save();
    canvas.translate(baseline.dx, baseline.dy);
    canvas.scale(size / 16);
    canvas.drawPicture(item.picture!);
    canvas.restore();
  }

  void dispose() {
    for (final item in _entries.values) {
      item.picture?.dispose();
    }
    _entries.clear();
    if (recordings > 0) _painter.dispose();
  }
}

class _Formula {
  _Formula(this.layout);
  final tex.MathLayout layout;
  int get weight => layout.items.length + 1;
  ui.Picture? picture;
}
