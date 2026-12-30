import 'dart:ui' as ui;

import 'package:val_latex_flutter/val_latex_flutter.dart' as tex;

typedef FormulaKey = (String, bool);
typedef PackedFormulas = Map<FormulaKey, ({int weight, List<Object?> data})>;

const formulaInk = ui.Color(0xff202a36);

/// Measurements in em are independent of the viewport, zoom and pixel ratio.
/// The vector recording is created only if the formula actually becomes visible.
class FormulaCache {
  // Pagination measures many more equations than the viewport paints. Evict
  // native pictures independently, so a forward scan cannot erase the next
  // page's measurements as it records the previous page.
  final _entries = <FormulaKey, _Formula>{};
  final _pictures = <FormulaKey, ui.Picture>{};
  int get pictureCount => _pictures.length;
  int get layoutWeight => _weight;

  PackedFormulas pack() => {
    for (final e in _entries.entries)
      e.key: (weight: e.value.weight, data: e.value.pack()),
  };

  void adopt(PackedFormulas packed) {
    for (final e in packed.entries) {
      if (!_entries.containsKey(e.key)) {
        _insert(e.key, _Formula.packed(e.value.weight, e.value.data));
      }
    }
  }

  // Only immutable formula data travels from the library to an editor.
  // Each view owns and releases its own native drawing resources.
  void reuseLayouts(FormulaCache source) {
    for (final e in source._entries.entries) {
      if (!_entries.containsKey(e.key)) _insert(e.key, e.value);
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
    final existing = _entries.remove(key);
    if (existing != null) return _entries[key] = existing;
    final layout = tex.layoutFormula(
      tex.parseLatex(source),
      options: tex.LayoutOptions(displayMode: display),
    );
    layouts++;
    final entry = _Formula(layout);
    _insert(key, entry);
    return entry;
  }

  void _insert(FormulaKey key, _Formula entry) {
    _weight += entry.weight;
    while (_entries.isNotEmpty && _weight > 24000) {
      final oldest = _entries.keys.first;
      _weight -= _entries.remove(oldest)!.weight;
      _pictures.remove(oldest)?.dispose();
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
    final key = (source, display);
    var picture = _pictures.remove(key);
    if (picture == null) {
      final item = _get(source, display);
      final recorder = ui.PictureRecorder();
      _painter.paint(
        ui.Canvas(recorder),
        ui.Offset.zero,
        item.layout.items,
        fontSize: 16,
        color: formulaInk,
      );
      picture = recorder.endRecording();
      recordings++;
    }
    if (_pictures.length >= 384) {
      _pictures.remove(_pictures.keys.first)!.dispose();
    }
    _pictures[key] = picture;
    canvas.save();
    canvas.translate(baseline.dx, baseline.dy);
    canvas.scale(size / 16);
    canvas.drawPicture(picture);
    canvas.restore();
  }

  void dispose() {
    for (final picture in _pictures.values) {
      picture.dispose();
    }
    _pictures.clear();
    _entries.clear();
    _weight = 0;
    if (recordings > 0) _painter.dispose();
  }
}

class _Formula {
  _Formula(tex.MathLayout layout)
    : _layout = layout,
      weight = layout.items.length + 1;
  _Formula.packed(this.weight, this._packed);

  final int weight;
  tex.MathLayout? _layout;
  List<Object?>? _packed;

  List<Object?> pack() => _packed ?? tex.encodeLayout(_layout!);

  tex.MathLayout get layout {
    if (_layout != null) return _layout!;
    final value = tex.decodeLayout(_packed!, [
      tex.MathFont.latinModern,
      tex.MathFont.stixTwo,
    ]);
    _packed = null;
    return _layout = value;
  }
}
