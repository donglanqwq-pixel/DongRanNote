import 'dart:math' as math;
import 'dart:ui';

import 'models.dart';
import 'note_text_layout.dart';

enum GeometryStudy {
  triangle('三角形'),
  circleLine('圆与直线'),
  parabola('抛物线'),
  function('函数'),
  transform('线性变换');

  const GeometryStudy(this.label);
  final String label;
}

/// A small arithmetic parser. The parsed tree is reused for every plot sample;
/// no executable source or application state enters evaluation.
class GeometryExpression {
  GeometryExpression(String source) {
    if (source.length > 256) throw const FormatException('表达式最多 256 个字符');
    final parser = _ExpressionParser(source);
    _evaluate = parser.parse();
  }

  late final double Function(double) _evaluate;

  double at(double x) {
    final value = _evaluate(x);
    return value.isFinite ? value : double.nan;
  }
}

typedef _Expression = double Function(double);

class _ExpressionParser {
  _ExpressionParser(this.source);
  final String source;
  int index = 0;
  int depth = 0;

  Never fail(String message) =>
      throw FormatException('$message（第 ${index + 1} 位）');

  void whitespace() {
    while (index < source.length && source[index].trim().isEmpty) {
      index++;
    }
  }

  bool take(String token) {
    whitespace();
    if (!source.startsWith(token, index)) return false;
    index += token.length;
    return true;
  }

  _Expression parse() {
    final result = sum();
    whitespace();
    if (index != source.length) fail('请使用 + − * / ^ 和括号');
    return result;
  }

  _Expression sum() {
    var left = product();
    while (true) {
      if (take('+')) {
        final a = left, b = product();
        left = (x) => a(x) + b(x);
      } else if (take('-') || take('−')) {
        final a = left, b = product();
        left = (x) => a(x) - b(x);
      } else {
        return left;
      }
    }
  }

  _Expression product() {
    var left = unary();
    while (true) {
      if (take('*') || take('×')) {
        final a = left, b = unary();
        left = (x) => a(x) * b(x);
      } else if (take('/') || take('÷')) {
        final a = left, b = unary();
        left = (x) => a(x) / b(x);
      } else {
        return left;
      }
    }
  }

  _Expression unary() {
    if (++depth > 48) fail('括号或幂嵌套过深');
    try {
      if (take('+')) return unary();
      if (take('-') || take('−')) {
        final value = unary();
        return (x) => -value(x);
      }
      final base = primary();
      if (take('^')) {
        final exponent = unary();
        return (x) => math.pow(base(x), exponent(x)).toDouble();
      }
      return base;
    } finally {
      depth--;
    }
  }

  _Expression primary() {
    if (take('(')) {
      final value = sum();
      if (!take(')')) fail('缺少右括号');
      return value;
    }
    whitespace();
    final number = RegExp(r'(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?')
        .matchAsPrefix(source, index);
    if (number != null) {
      index = number.end;
      final value = double.tryParse(number[0]!);
      if (value == null || !value.isFinite) fail('数值超出范围');
      return (_) => value;
    }
    final word = RegExp(r'[a-zA-Z]+|π').matchAsPrefix(source, index);
    if (word == null) fail('请输入数值、x 或函数');
    index = word.end;
    final name = word[0]!.toLowerCase();
    if (name == 'x') return (x) => x;
    if (name == 'pi' || name == 'π') return (_) => math.pi;
    if (name == 'e') return (_) => math.e;
    final double Function(double) operation = switch (name) {
      'sin' => math.sin,
      'cos' => math.cos,
      'tan' => math.tan,
      'sqrt' => math.sqrt,
      'abs' => (x) => x.abs(),
      'ln' || 'log' => math.log,
      'exp' => math.exp,
      _ => fail('未知函数 $name'),
    };
    if (!take('(')) fail('函数后需要括号');
    final argument = sum();
    if (!take(')')) fail('缺少右括号');
    return (x) => operation(argument(x));
  }
}

/// World coordinates use the usual mathematical upward y axis.
const geometryWorld = Rect.fromLTWH(-5, -4, 10, 8);

class GeometryTrace {
  const GeometryTrace(this.points, {this.color = 0xff3b82f6, this.width = 2});
  final List<Offset> points;
  final int color;
  final double width;
}

class GeometryLabel {
  const GeometryLabel(
    this.position,
    this.text, {
    this.color = 0xff253849,
    this.anchor = Offset.zero,
    this.heading = false,
  });
  final Offset position;
  final String text;
  final int color;
  final Offset anchor;
  final bool heading;
}

class GeometryDiagram {
  const GeometryDiagram(this.traces, this.labels);
  final List<GeometryTrace> traces;
  final List<GeometryLabel> labels;

  /// Existing ink and text primitives keep the inserted figure editable and
  /// exportable without a new document type or a live studio subscription.
  List<NoteObject> objects(Size extent) {
    if (!extent.width.isFinite ||
        !extent.height.isFinite ||
        extent.width <= 0 ||
        extent.height <= 0) {
      throw ArgumentError.value(extent, 'extent', '画幅必须为有限正数');
    }
    final scale = math.min(extent.width / 10, extent.height / 8) * .9;
    final origin = Offset(
      (extent.width - 10 * scale) / 2,
      (extent.height - 8 * scale) / 2,
    );
    Offset project(Offset p) =>
        origin + Offset((p.dx + 5) * scale, (4 - p.dy) * scale);
    final group = newId('geometry');
    final result = <NoteObject>[];
    for (final trace in traces) {
      if (trace.points.length < 2) continue;
      final points = trace.points.map(project).toList();
      final left = points.map((p) => p.dx).reduce(math.min);
      final top = points.map((p) => p.dy).reduce(math.min);
      final right = points.map((p) => p.dx).reduce(math.max);
      final bottom = points.map((p) => p.dy).reduce(math.max);
      result.add(
        NoteObject(
          id: newId('geometry_ink'),
          type: ObjectType.ink,
          groupId: group,
          position: Offset(left, top),
          width: math.max(scale * .001, right - left),
          height: math.max(scale * .001, bottom - top),
          points: [for (final p in points) InkPoint(p.dx - left, p.dy - top)],
          color: trace.color,
          strokeWidth: trace.width * scale / 50,
          brush: BrushKind.ballpoint,
          smoothing: 0,
          pressureEnabled: false,
          speedEnabled: false,
          tiltEnabled: false,
        ),
      );
    }
    for (final label in labels) {
      final p = project(label.position);
      final fontSize = .29 * scale;
      final paragraph = layoutNoteText(
        NoteObject(
          id: 'geometry-label-measure',
          type: ObjectType.text,
          text: label.text,
          fontSize: fontSize,
          width: 9 * scale,
        ),
      );
      // Use the same font family as the inserted text, with room for its
      // natural line height rather than estimating width from character count.
      final width = math.min(
        9 * scale,
        paragraph.maxIntrinsicWidth + .15 * scale,
      );
      final height = math.min(7 * scale, paragraph.height + .15 * scale);
      paragraph.dispose();
      result.add(
        NoteObject(
          id: newId('geometry_text'),
          type: ObjectType.text,
          groupId: group,
          position: Offset(
            (p.dx - width * label.anchor.dx).clamp(
              origin.dx,
              origin.dx + 10 * scale - width,
            ),
            (p.dy - height * label.anchor.dy).clamp(
              origin.dy,
              origin.dy + 8 * scale - height,
            ),
          ),
          width: width,
          height: height,
          fontSize: fontSize,
          text: label.text,
          color: label.color,
        ),
      );
    }
    return result;
  }
}

List<double> geometryTriangleAngles(List<Offset> vertices) => [
  for (var i = 0; i < 3; i++)
    _angle(
      vertices[(i + 1) % 3] - vertices[i],
      vertices[(i + 2) % 3] - vertices[i],
    ),
];

double _angle(Offset a, Offset b) {
  final length = a.distance * b.distance;
  if (length < 1e-9) return double.nan;
  return math.acos(((a.dx * b.dx + a.dy * b.dy) / length).clamp(-1, 1)) *
      180 /
      math.pi;
}

/// Infinite line, including a tangent once. A collapsed line has no direction.
List<Offset> geometryLineCircle(Offset a, Offset b, {double radius = 2.4}) {
  final d = b - a;
  final aa = d.distanceSquared;
  if (aa < 1e-12) return [];
  final bb = 2 * (a.dx * d.dx + a.dy * d.dy);
  final cc = a.distanceSquared - radius * radius;
  final discriminant = bb * bb - 4 * aa * cc;
  final tolerance = 1e-10 * math.max(1.0, bb * bb + (4 * aa * cc).abs());
  if (discriminant < -tolerance) return [];
  if (discriminant.abs() <= tolerance) return [a + d * (-bb / (2 * aa))];
  final root = math.sqrt(discriminant);
  return [a + d * ((-bb - root) / (2 * aa)), a + d * ((-bb + root) / (2 * aa))];
}

Offset? _clipPoint(Offset a, Offset b, double t) {
  final p = a + (b - a) * t;
  return p.dx.isFinite && p.dy.isFinite ? p : null;
}

List<Offset>? _clipLine(Offset a, Offset b) {
  final d = b - a;
  var start = 0.0, end = 1.0;
  final p = [-d.dx, d.dx, -d.dy, d.dy];
  final q = [a.dx + 5, 5 - a.dx, a.dy + 4, 4 - a.dy];
  for (var i = 0; i < 4; i++) {
    if (p[i].abs() < 1e-12) {
      if (q[i] < 0) return null;
      continue;
    }
    final t = q[i] / p[i];
    if (p[i] < 0) {
      start = math.max(start, t);
    } else {
      end = math.min(end, t);
    }
    if (start > end) return null;
  }
  final first = _clipPoint(a, b, start), last = _clipPoint(a, b, end);
  return first == null || last == null ? null : [first, last];
}

/// Fixed, bounded sampling with a midpoint test; undefined spans and poles
/// break traces instead of producing vertical bridges across the paper.
List<List<Offset>> geometryFunctionPlot(double Function(double) evaluate) {
  final traces = <List<Offset>>[];
  List<Offset>? active;
  const count = 640;
  for (var i = 0; i < count; i++) {
    final x0 = -5 + 10 * i / count, x1 = -5 + 10 * (i + 1) / count;
    final y0 = evaluate(x0), y1 = evaluate(x1);
    final middle = evaluate((x0 + x1) / 2);
    if (!y0.isFinite ||
        !y1.isFinite ||
        !middle.isFinite ||
        (middle - (y0 + y1) / 2).abs() > 1 ||
        y0.abs() > 1e8 ||
        y1.abs() > 1e8) {
      active = null;
      continue;
    }
    final segment = _clipLine(Offset(x0, y0), Offset(x1, y1));
    if (segment == null) {
      active = null;
      continue;
    }
    if (active == null || (active.last - segment.first).distance > 1e-7) {
      active = [segment.first];
      traces.add(active);
    }
    active.add(segment.last);
  }
  return traces;
}

Offset geometryClampHandle(Offset value) =>
    Offset(value.dx.clamp(-4.3, 4.3), value.dy.clamp(-3.3, 3.3));

String geometryParabolaFormula(double a, double h, double k) {
  String number(double value) => value == value.roundToDouble()
      ? value.toInt().toString()
      : value.toStringAsFixed(1);
  if (a == 0) return 'y = ${k < 0 ? '−' : ''}${number(k.abs())}';
  final shifted = h == 0
      ? 'x²'
      : '(x ${h < 0 ? '+' : '−'} ${number(h.abs())})²';
  final coefficient = a.abs() == 1 ? '' : number(a.abs());
  final constant = k == 0 ? '' : ' ${k < 0 ? '−' : '+'} ${number(k.abs())}';
  return 'y = ${a < 0 ? '−' : ''}$coefficient$shifted$constant';
}

class GeometryStudioState {
  GeometryStudy study = GeometryStudy.triangle;
  final triangle = [
    const Offset(-2.6, -1.8),
    const Offset(2.8, -1.8),
    const Offset(-.8, 2.5),
  ];
  final line = [const Offset(-3.5, -1), const Offset(3.5, 1)];
  final basis = [const Offset(1.8, .5), const Offset(.4, 1.6)];
  double a = .6, h = 0, k = -1;
  String functionSource = 'sin(x)';
  GeometryExpression expression = GeometryExpression('sin(x)');

  List<Offset> get handles => switch (study) {
    GeometryStudy.triangle => triangle,
    GeometryStudy.circleLine => line,
    GeometryStudy.transform => basis,
    _ => const [],
  };

  String handleName(int index) => switch (study) {
    GeometryStudy.triangle => ['顶点 A', '顶点 B', '顶点 C'][index],
    GeometryStudy.circleLine => '直线控制点 ${index + 1}',
    GeometryStudy.transform => '基向量 ${index + 1}',
    _ => '',
  };

  void moveHandle(int index, Offset value) {
    handles[index] = geometryClampHandle(value);
  }

  GeometryDiagram diagram({bool dark = false}) {
    final neutral = dark ? 0xffdce4ef : 0xff253849;
    final grid = dark ? 0xff50596a : 0xffc6cfd9;
    const blue = 0xff3b82f6, orange = 0xffc77c32, purple = 0xff9471dc;
    final traces = <GeometryTrace>[];
    final labels = <GeometryLabel>[];
    void linePath(Offset a, Offset b, {int color = blue, double width = 2}) {
      final clipped = _clipLine(a, b);
      if (clipped != null) {
        traces.add(GeometryTrace(clipped, color: color, width: width));
      }
    }

    void circle(Offset center, double radius, int color) => traces.add(
      GeometryTrace([
        for (var i = 0; i <= 100; i++)
          center +
              Offset(math.cos(i * math.pi / 50), math.sin(i * math.pi / 50)) *
                  radius,
      ], color: color),
    );
    void label(Offset p, String text, [int? color]) => labels.add(
      GeometryLabel(
        p,
        text,
        color: color ?? neutral,
        heading: p == const Offset(-4.5, 3.5),
      ),
    );
    if (study != GeometryStudy.triangle) {
      for (var i = -4; i <= 4; i++) {
        linePath(
          Offset(i.toDouble(), -4),
          Offset(i.toDouble(), 4),
          color: grid,
          width: .7,
        );
        linePath(
          Offset(-5, i.toDouble()),
          Offset(5, i.toDouble()),
          color: grid,
          width: .7,
        );
      }
      linePath(
        const Offset(-5, 0),
        const Offset(5, 0),
        color: neutral,
        width: 1,
      );
      linePath(
        const Offset(0, -4),
        const Offset(0, 4),
        color: neutral,
        width: 1,
      );
      label(const Offset(4.5, -.15), 'x');
      label(const Offset(.15, 3.8), 'y');
      label(const Offset(.12, -.12), '0');
    }
    switch (study) {
      case GeometryStudy.triangle:
        traces.add(GeometryTrace([...triangle, triangle.first], width: 2.5));
        final angles = geometryTriangleAngles(triangle);
        final centroid = triangle.reduce((a, b) => a + b) / 3;
        for (var i = 0; i < 3; i++) {
          final text = angles[i].isFinite
              ? '${angles[i].toStringAsFixed(1)}°'
              : '重合';
          final outward = triangle[i] - centroid;
          final direction = outward.distance < 1e-6
              ? const Offset(0, 1)
              : outward / outward.distance;
          labels.add(
            GeometryLabel(
              triangle[i] + direction * .5,
              '${['A', 'B', 'C'][i]}  $text',
              color: neutral,
              anchor: Offset(.5, direction.dy > 0 ? 1 : 0),
            ),
          );
        }
      case GeometryStudy.circleLine:
        circle(Offset.zero, 2.4, purple);
        final direction = line[1] - line[0];
        if (direction.distance > 1e-6) {
          linePath(
            line[0] - direction * 100,
            line[1] + direction * 100,
            width: 2.5,
          );
        }
        final intersections = geometryLineCircle(line[0], line[1]);
        label(const Offset(-4.5, 3.5), '${intersections.length} 个交点');
        for (var i = 0; i < intersections.length; i++) {
          final p = intersections[i];
          circle(p, .08, orange);
          final outward = p / p.distance;
          labels.add(
            GeometryLabel(
              p + outward * .65,
              '(${p.dx.toStringAsFixed(2)}, ${p.dy.toStringAsFixed(2)})',
              color: orange,
              anchor: Offset(outward.dx < 0 ? 1 : 0, outward.dy > 0 ? 1 : 0),
            ),
          );
        }
      case GeometryStudy.parabola:
        for (final trace in geometryFunctionPlot(
          (x) => a * (x - h) * (x - h) + k,
        )) {
          traces.add(GeometryTrace(trace, width: 2.5));
        }
        label(const Offset(-4.5, 3.5), geometryParabolaFormula(a, h, k));
      case GeometryStudy.function:
        for (final trace in geometryFunctionPlot(expression.at)) {
          traces.add(GeometryTrace(trace, width: 2.5));
        }
        label(const Offset(-4.5, 3.5), 'y = $functionSource');
      case GeometryStudy.transform:
        Offset transform(double x, double y) => basis[0] * x + basis[1] * y;
        for (var i = -5; i <= 5; i++) {
          linePath(
            transform(i.toDouble(), -5),
            transform(i.toDouble(), 5),
            color: blue,
            width: 1,
          );
          linePath(
            transform(-5, i.toDouble()),
            transform(5, i.toDouble()),
            color: purple,
            width: 1,
          );
        }
        linePath(Offset.zero, basis[0], color: blue, width: 3);
        linePath(Offset.zero, basis[1], color: orange, width: 3);
        label(basis[0] + const Offset(.15, -.15), 'u', blue);
        label(basis[1] + const Offset(.15, -.15), 'v', orange);
        final determinant =
            basis[0].dx * basis[1].dy - basis[0].dy * basis[1].dx;
        label(
          const Offset(-4.5, 3.5),
          'det = ${determinant.toStringAsFixed(2)}',
        );
    }
    return GeometryDiagram(traces, [
      ...labels.where((label) => label.heading),
      ...labels.where((label) => !label.heading),
    ]);
  }
}
