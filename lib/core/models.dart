import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui';

import 'note_link.dart';
export 'note_link.dart';

part 'paper_state.dart';

/// The native exchange format is versioned independently of the application.
const int documentSchemaVersion = 1;
const int currentInkVersion = 10;
const Object _notProvided = Object();
final math.Random _idRandom = math.Random.secure();

String newId([String prefix = 'id']) =>
    '${prefix}_${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}_'
    '${_idRandom.nextInt(0x7fffffff).toRadixString(36)}'
    '${_idRandom.nextInt(0x7fffffff).toRadixString(36)}';

enum ObjectType { ink, image, text, shape }

enum BrushKind { fountain, ballpoint, pencil, brush, highlighter }

enum ShapeKind {
  line,
  arrow,
  rectangle,
  circle,
  ellipse,
  triangle,
  parallelogram,
  trapezoid,
}

enum BackgroundKind { blank, ruled, grid, dots, pdf, image, markdown }

extension BackgroundSource on BackgroundKind {
  bool get isDocument =>
      this == BackgroundKind.pdf || this == BackgroundKind.markdown;
  bool get hasSource => isDocument || this == BackgroundKind.image;
}

typedef MarkdownRange = ({
  int firstBlock,
  int firstLine,
  int lastBlock,
  int endLine,
});

/// An annotation sheet beyond the current end of its Markdown text. It stays
/// with the source so a later reflow can put text back on the same sheet.
const emptyMarkdownRange = (
  firstBlock: 0,
  firstLine: 0,
  lastBlock: 0,
  endLine: 0,
);

enum PaperTheme { original, light, dark }

double finiteNumber(Object? value, [double fallback = 0]) {
  if (value == null) return fallback;
  if (value is! num || !value.isFinite || value.toDouble().abs() > 1e15) {
    throw const FormatException('坐标或数值无效');
  }
  return value.toDouble();
}

/// Document angles are radians in one positive turn; gestures may stay unwrapped.
double normalizeRotation(double radians) {
  if (!radians.isFinite || (radians >= 0 && radians < 2 * math.pi)) {
    return radians;
  }
  return radians % (2 * math.pi);
}

double rotationDegrees(double radians) =>
    normalizeRotation(radians) * 180 / math.pi;

double _coordinate(Object? value) {
  final number = finiteNumber(value);
  if (number.abs() > 1e9) throw const FormatException('坐标超出安全范围');
  return number;
}

T _enumValue<T extends Enum>(List<T> values, Object? name, T fallback) {
  if (name == null) return fallback;
  return values.firstWhere(
    (v) => v.name == name,
    orElse: () => throw FormatException('不支持的类型：$name'),
  );
}

Offset offsetFromJson(Object? value) {
  if (value == null) return Offset.zero;
  final list = value as List;
  if (list.length != 2) throw const FormatException('坐标格式无效');
  return Offset(_coordinate(list[0]), _coordinate(list[1]));
}

Rect cropFromJson(Object? value) {
  if (value == null) return const Rect.fromLTWH(0, 0, 1, 1);
  final list = value as List;
  if (list.length != 4) throw const FormatException('裁剪格式无效');
  final rect = Rect.fromLTWH(
    finiteNumber(list[0]),
    finiteNumber(list[1]),
    finiteNumber(list[2]),
    finiteNumber(list[3]),
  );
  if (rect.width < 1e-6 ||
      rect.height < 1e-6 ||
      rect.left < 0 ||
      rect.top < 0 ||
      rect.right > 1.000001 ||
      rect.bottom > 1.000001) {
    throw const FormatException('裁剪区域超出原始资源');
  }
  return rect;
}

List<double> rectToJson(Rect rect) => [
  rect.left,
  rect.top,
  rect.width,
  rect.height,
];

class InkPoint {
  const InkPoint(
    this.x,
    this.y, {
    this.time = 0,
    this.pressure = 0.5,
    this.tilt = 0,
    this.orientation = 0,
  });
  final double x;
  final double y;

  /// Monotonic milliseconds relative to the start of the input stream.
  final double time;

  /// Normalized pressure, with 0.5 used when hardware data is unavailable.
  final double pressure;
  final double tilt;
  final double orientation;
  Offset get offset => Offset(x, y);

  /// A stationary sample may still carry a new timestamp, pressure or angle.
  bool sameSampleAs(InkPoint other) =>
      x == other.x &&
      y == other.y &&
      time == other.time &&
      pressure == other.pressure &&
      tilt == other.tilt &&
      orientation == other.orientation;
  InkPoint copyWith({
    double? x,
    double? y,
    double? time,
    double? pressure,
    double? tilt,
    double? orientation,
  }) => InkPoint(
    x ?? this.x,
    y ?? this.y,
    time: time ?? this.time,
    pressure: pressure ?? this.pressure,
    tilt: tilt ?? this.tilt,
    orientation: orientation ?? this.orientation,
  );
  InkPoint translated(Offset delta) =>
      copyWith(x: x + delta.dx, y: y + delta.dy);
  static InkPoint lerp(InkPoint a, InkPoint b, double t) => InkPoint(
    a.x + (b.x - a.x) * t,
    a.y + (b.y - a.y) * t,
    time: a.time + (b.time - a.time) * t,
    pressure: a.pressure + (b.pressure - a.pressure) * t,
    tilt: a.tilt + (b.tilt - a.tilt) * t,
    orientation: a.orientation + (b.orientation - a.orientation) * t,
  );
  List<double> toJson() => [x, y, time, pressure, tilt, orientation];
  factory InkPoint.fromJson(Object? json) {
    final p = json as List;
    if (p.length < 2 || p.length > 6) {
      throw const FormatException('笔迹采样格式无效');
    }
    return InkPoint(
      _coordinate(p[0]),
      _coordinate(p[1]),
      time: p.length > 2 ? finiteNumber(p[2]) : 0,
      pressure: (p.length > 3 ? finiteNumber(p[3], 0.5) : 0.5).clamp(0, 1),
      tilt: p.length > 4 ? finiteNumber(p[4]) : 0,
      orientation: p.length > 5 ? finiteNumber(p[5]) : 0,
    );
  }
}

/// An unmodifiable view alone is not immutable: its caller may still own and
/// mutate the backing list. Only this private, defensively copied collection
/// is safe to share between transform snapshots and undo history.
class _FrozenList<T> extends UnmodifiableListView<T> {
  _FrozenList(List<T> source) : super(List<T>.of(source, growable: false));
  _FrozenList.append(List<T> base, List<T> additions)
    : super([...base, ...additions]);
  _FrozenList.replace(List<T> base, int index, T value)
    : super(List<T>.of(base, growable: false)..[index] = value);
}

List<T> _freeze<T>(List<T> values) =>
    values is _FrozenList<T> ? values : _FrozenList<T>(values);

class BrushPreset {
  const BrushPreset({
    this.kind = BrushKind.fountain,
    this.color = 0xff243346,
    this.width = 2.6,
    this.opacity = 1,
    this.pressureEnabled = true,
    this.speedEnabled = true,
    this.tiltEnabled = true,
    this.tiltShading = true,
    this.inkVersion = currentInkVersion,
    this.smoothing = 1,
  });
  final BrushKind kind;
  final int color;
  final double width;
  final double opacity;
  final bool pressureEnabled;
  final bool speedEnabled;
  final bool tiltEnabled;
  final bool tiltShading;

  /// Material response stored with strokes; version 1 retains historical ink.
  final int inkVersion;

  /// Corner rounding strength; 1 preserves the original midpoint spline.
  final double smoothing;
  BrushPreset copyWith({
    BrushKind? kind,
    int? color,
    double? width,
    double? opacity,
    bool? pressureEnabled,
    bool? speedEnabled,
    bool? tiltEnabled,
    bool? tiltShading,
    int? inkVersion,
    double? smoothing,
  }) => BrushPreset(
    kind: kind ?? this.kind,
    color: color ?? this.color,
    width: width ?? this.width,
    opacity: opacity ?? this.opacity,
    pressureEnabled: pressureEnabled ?? this.pressureEnabled,
    speedEnabled: speedEnabled ?? this.speedEnabled,
    tiltEnabled: tiltEnabled ?? this.tiltEnabled,
    tiltShading: tiltShading ?? this.tiltShading,
    inkVersion: inkVersion ?? this.inkVersion,
    smoothing: smoothing ?? this.smoothing,
  );
  Map<String, dynamic> toJson() => {
    'kind': kind.name,
    'color': color,
    'width': width,
    'opacity': opacity,
    'pressureEnabled': pressureEnabled,
    'speedEnabled': speedEnabled,
    'tiltEnabled': tiltEnabled,
    'tiltShading': tiltShading,
    'inkVersion': inkVersion,
    'smoothing': smoothing,
  };
  factory BrushPreset.fromJson(Map<String, dynamic> j) => BrushPreset(
    kind: _enumValue(BrushKind.values, j['kind'], BrushKind.fountain),
    color: j['color'] as int? ?? 0xff243346,
    width: finiteNumber(j['width'], 2.6).clamp(0.1, 150),
    opacity: finiteNumber(j['opacity'], 1).clamp(0, 1),
    pressureEnabled: j['pressureEnabled'] as bool? ?? true,
    speedEnabled: j['speedEnabled'] as bool? ?? true,
    tiltEnabled: j['tiltEnabled'] as bool? ?? true,
    tiltShading: j['tiltShading'] as bool? ?? true,
    inkVersion: j['inkVersion'] as int? ?? currentInkVersion,
    smoothing: finiteNumber(j['smoothing'], 1).clamp(0, 1),
  );
}

/// All editable objects share a single transform. Local coordinates are mapped
/// by translate(position + size/2), rotate, scale, translate(-size/2).
/// Image crop rectangles always refer to the *original* image in [0,1].
class NoteObject {
  NoteObject({
    required this.id,
    required this.type,
    this.position = Offset.zero,
    this.width = 100,
    this.height = 100,
    double rotation = 0,
    this.scaleX = 1,
    this.scaleY = 1,
    this.locked = false,
    this.groupId,
    this.crossPageId,
    this.link,
    this.opacity = 1,
    this.color = 0xff243346,
    this.strokeWidth = 2.6,
    List<InkPoint> points = const [],
    this.brush = BrushKind.fountain,
    this.pressureEnabled = true,
    this.speedEnabled = true,
    this.tiltEnabled = true,
    this.tiltShading = false,
    this.inkVersion = 1,
    this.smoothing = 1,
    this.text = '',
    this.inkCompacted = false,
    this.fontSize = 20,
    this.fontFamily = 'sans-serif',
    this.bold = false,
    this.textAlign = 'left',
    this.shape = ShapeKind.rectangle,
    this.sideOffsets,
    this.fillColor,
    this.assetId,
    this.crop = const Rect.fromLTWH(0, 0, 1, 1),
    this.imageBorder = false,
  }) : rotation = normalizeRotation(rotation),
       points = _freeze(points);
  final String id;
  final ObjectType type;
  final Offset position;
  final double width, height, rotation, scaleX, scaleY;
  final bool locked;
  final String? groupId;

  /// Links page-clipped views of one object in continuous document space.
  final String? crossPageId;
  final NoteLink? link;
  final double opacity;
  final int color;
  final double strokeWidth;
  final List<InkPoint> points;

  /// This immutable sequence has had its one compaction assessment. Copy and
  /// transform preserve it; a genuinely replaced sequence needs a fresh pass.
  final bool inkCompacted;
  final BrushKind brush;
  final bool pressureEnabled, speedEnabled, tiltEnabled, tiltShading;
  final int inkVersion;
  final double smoothing;
  final String text;
  final double fontSize;
  final String fontFamily;
  final bool bold;
  final String textAlign;
  final ShapeKind shape;

  /// Signed top-to-bottom horizontal shifts of the left and right edges,
  /// measured as fractions of the local bounding width.
  final Offset? sideOffsets;
  final int? fillColor;
  final String? assetId;
  final Rect crop;

  /// Images use [color] and [strokeWidth] for an optional inside border.
  final bool imageBorder;

  /// Local ink rendering ignores document placement and selection metadata.
  /// Samples are immutable, so identity also preserves timing and sensor data.
  bool hasSameInkAppearance(NoteObject other) =>
      color == other.color &&
      opacity == other.opacity &&
      hasSameInkGeometry(other);

  bool hasSameInkGeometry(NoteObject other) =>
      type == ObjectType.ink &&
      other.type == ObjectType.ink &&
      identical(points, other.points) &&
      brush == other.brush &&
      strokeWidth == other.strokeWidth &&
      pressureEnabled == other.pressureEnabled &&
      speedEnabled == other.speedEnabled &&
      tiltEnabled == other.tiltEnabled &&
      tiltShading == other.tiltShading &&
      inkVersion == other.inkVersion &&
      smoothing == other.smoothing;

  double get imageBorderWidth => imageBorder && type == ObjectType.image
      ? math.min(strokeWidth, math.min(width, height))
      : 0;
  Size get size => Size(width, height);
  Offset get center => position + Offset(width / 2, height / 2);
  BrushPreset get brushPreset => BrushPreset(
    kind: brush,
    color: color,
    width: strokeWidth,
    opacity: opacity,
    pressureEnabled: pressureEnabled,
    speedEnabled: speedEnabled,
    tiltEnabled: tiltEnabled,
    tiltShading: tiltShading,
    inkVersion: inkVersion,
    smoothing: smoothing,
  );
  NoteObject copyWith({
    String? id,
    ObjectType? type,
    Offset? position,
    double? width,
    double? height,
    double? rotation,
    double? scaleX,
    double? scaleY,
    bool? locked,
    Object? groupId = _notProvided,
    Object? crossPageId = _notProvided,
    Object? link = _notProvided,
    double? opacity,
    int? color,
    double? strokeWidth,
    List<InkPoint>? points,
    bool? inkCompacted,
    BrushKind? brush,
    bool? pressureEnabled,
    bool? speedEnabled,
    bool? tiltEnabled,
    bool? tiltShading,
    int? inkVersion,
    double? smoothing,
    String? text,
    double? fontSize,
    String? fontFamily,
    bool? bold,
    String? textAlign,
    ShapeKind? shape,
    Object? fillColor = _notProvided,
    Object? assetId = _notProvided,
    Rect? crop,
    bool? imageBorder,
  }) => NoteObject(
    id: id ?? this.id,
    type: type ?? this.type,
    position: position ?? this.position,
    width: width ?? this.width,
    height: height ?? this.height,
    rotation: rotation ?? this.rotation,
    scaleX: scaleX ?? this.scaleX,
    scaleY: scaleY ?? this.scaleY,
    locked: locked ?? this.locked,
    groupId: identical(groupId, _notProvided)
        ? this.groupId
        : groupId as String?,
    crossPageId: identical(crossPageId, _notProvided)
        ? this.crossPageId
        : crossPageId as String?,
    link: identical(link, _notProvided) ? this.link : link as NoteLink?,
    opacity: opacity ?? this.opacity,
    color: color ?? this.color,
    strokeWidth: strokeWidth ?? this.strokeWidth,
    points: points ?? this.points,
    inkCompacted:
        inkCompacted ??
        (points == null || identical(points, this.points)
            ? this.inkCompacted
            : false),
    brush: brush ?? this.brush,
    pressureEnabled: pressureEnabled ?? this.pressureEnabled,
    speedEnabled: speedEnabled ?? this.speedEnabled,
    tiltEnabled: tiltEnabled ?? this.tiltEnabled,
    tiltShading: tiltShading ?? this.tiltShading,
    inkVersion: inkVersion ?? this.inkVersion,
    smoothing: smoothing ?? this.smoothing,
    text: text ?? this.text,
    fontSize: fontSize ?? this.fontSize,
    fontFamily: fontFamily ?? this.fontFamily,
    bold: bold ?? this.bold,
    textAlign: textAlign ?? this.textAlign,
    shape: shape ?? this.shape,
    sideOffsets: shape == null || shape == this.shape ? sideOffsets : null,
    fillColor: identical(fillColor, _notProvided)
        ? this.fillColor
        : fillColor as int?,
    assetId: identical(assetId, _notProvided)
        ? this.assetId
        : assetId as String?,
    crop: crop ?? this.crop,
    imageBorder: imageBorder ?? this.imageBorder,
  );
  NoteObject clone({Offset offset = const Offset(16, 16), String? groupId}) =>
      copyWith(
        id: newId('object'),
        crossPageId: null,
        position: position + offset,
        groupId: groupId,
        locked: false,
      );
  Map<String, dynamic> toJson() =>
      toJsonFields(points: points.map((p) => p.toJson()).toList());

  /// Omit points for split records; preserve field order for streaming JSON.
  Map<String, dynamic> toJsonFields({List<List<double>>? points}) => {
    'id': id,
    'type': type.name,
    'position': [position.dx, position.dy],
    'width': width,
    'height': height,
    'rotation': rotation,
    'scaleX': scaleX,
    'scaleY': scaleY,
    'locked': locked,
    'groupId': groupId,
    if (crossPageId != null) 'crossPageId': crossPageId,
    if (link != null) 'link': link!.toJson(),
    'opacity': opacity,
    'color': color,
    'strokeWidth': strokeWidth,
    'points': ?points,
    if (inkCompacted) 'inkCompacted': true,
    'brush': brush.name,
    'pressureEnabled': pressureEnabled,
    'speedEnabled': speedEnabled,
    'tiltEnabled': tiltEnabled,
    'tiltShading': tiltShading,
    'inkVersion': inkVersion,
    'smoothing': smoothing,
    'text': text,
    'fontSize': fontSize,
    'fontFamily': fontFamily,
    'bold': bold,
    'textAlign': textAlign,
    'shape': shape.name,
    if (sideOffsets case final d?) 'sideOffsets': [d.dx, d.dy],
    'fillColor': fillColor,
    'assetId': assetId,
    'crop': rectToJson(crop),
    if (imageBorder) 'imageBorder': true,
  };
  factory NoteObject.fromJson(Map<String, dynamic> j) {
    final width = finiteNumber(j['width'], 100);
    final height = finiteNumber(j['height'], 100);
    final sx = finiteNumber(j['scaleX'], 1), sy = finiteNumber(j['scaleY'], 1);
    if (width < 1e-6 ||
        height < 1e-6 ||
        sx.abs() < 0.00001 ||
        sy.abs() < 0.00001 ||
        width > 1000000 ||
        height > 1000000 ||
        sx.abs() > 1000 ||
        sy.abs() > 1000) {
      throw const FormatException('对象尺寸或变换无效');
    }
    final kind = _enumValue(ShapeKind.values, j['shape'], ShapeKind.rectangle);
    final sides = j['sideOffsets'] == null
        ? null
        : offsetFromJson(j['sideOffsets']);
    if (sides != null &&
        ((kind != ShapeKind.parallelogram && kind != ShapeKind.trapezoid) ||
            (kind == ShapeKind.parallelogram && sides.dx != sides.dy) ||
            sides.dx.abs() >= 1 ||
            sides.dy.abs() >= 1 ||
            (sides.dx - sides.dy).abs() >= 1)) {
      throw const FormatException('四边形边线偏移无效');
    }
    final alignment = j['textAlign'] as String? ?? 'left';
    if (!{'left', 'center', 'right'}.contains(alignment)) {
      throw const FormatException('不支持的文字对齐方式');
    }
    return NoteObject(
      id: j['id'] as String,
      type: _enumValue(ObjectType.values, j['type'], ObjectType.ink),
      position: offsetFromJson(j['position']),
      width: width,
      height: height,
      rotation: finiteNumber(j['rotation']),
      scaleX: sx,
      scaleY: sy,
      locked: j['locked'] as bool? ?? false,
      groupId: j['groupId'] as String?,
      crossPageId: j['crossPageId'] as String?,
      link: j['link'] == null ? null : NoteLink.fromJson(j['link']),
      opacity: finiteNumber(j['opacity'], 1).clamp(0, 1),
      color: j['color'] as int? ?? 0xff243346,
      strokeWidth: finiteNumber(j['strokeWidth'], 2.6).clamp(0.1, 150),
      points: (j['points'] as List? ?? []).map(InkPoint.fromJson).toList(),
      brush: _enumValue(BrushKind.values, j['brush'], BrushKind.fountain),
      pressureEnabled: j['pressureEnabled'] as bool? ?? true,
      speedEnabled: j['speedEnabled'] as bool? ?? true,
      tiltEnabled: j['tiltEnabled'] as bool? ?? true,
      tiltShading: j['tiltShading'] as bool? ?? false,
      inkVersion: j['inkVersion'] as int? ?? 1,
      smoothing: finiteNumber(j['smoothing'], 1).clamp(0, 1),
      inkCompacted: j['inkCompacted'] as bool? ?? false,
      text: j['text'] as String? ?? '',
      fontSize: finiteNumber(j['fontSize'], 20).clamp(1, 1000),
      fontFamily: j['fontFamily'] as String? ?? 'sans-serif',
      bold: j['bold'] as bool? ?? false,
      textAlign: alignment,
      shape: kind,
      sideOffsets: sides,
      fillColor: j['fillColor'] as int?,
      assetId: j['assetId'] as String?,
      crop: cropFromJson(j['crop']),
      imageBorder: j['imageBorder'] as bool? ?? false,
    );
  }
}

/// Normalized source rectangle for a paper-sized crop. The longest selected
/// dimension encodes zoom relative to the full, aspect-filling image.
Rect fitPaperCrop({
  required double imageAspect,
  required double paperAspect,
  Rect selection = const Rect.fromLTWH(0, 0, 1, 1),
}) {
  final extent = math.max(selection.width, selection.height).clamp(0.0, 1.0);
  final ratio = paperAspect / imageAspect;
  final w = extent * math.min(1.0, ratio);
  final h = extent * math.min(1.0, 1 / ratio);
  return Rect.fromLTWH(
    (selection.center.dx - w / 2).clamp(0.0, 1 - w),
    (selection.center.dy - h / 2).clamp(0.0, 1 - h),
    w,
    h,
  );
}

class PageBackground {
  const PageBackground({
    this.kind = BackgroundKind.blank,
    this.color = 0xfffffefa,
    this.theme = PaperTheme.original,
    this.pdfBrightnessInverted = false,
    this.pdfNotesHidden = false,
    this.assetId,
    this.sourcePage = 0,
    this.markdownRange,
    this.markdownStart,
    this.markdownEnd,
    this.markdownContinuous = false,
    this.crop = const Rect.fromLTWH(0, 0, 1, 1),
  });
  final BackgroundKind kind;
  final int color;
  final PaperTheme theme;
  final bool pdfBrightnessInverted;
  final bool pdfNotesHidden;
  final String? assetId;

  /// Inclusive block bounds and the last line's exclusive end in Markdown.
  final MarkdownRange? markdownRange;

  /// A block split across different paper widths cannot use the preceding
  /// sheet's line numbers. These optional UTF-16 offsets delimit the source
  /// text laid out in the first/last block, one offset per table cell.
  final List<int>? markdownStart, markdownEnd;

  /// Newly imported Markdown sheets share a continuous paper surface.
  final bool markdownContinuous;

  /// Zero-based index in the preserved source document.
  final int sourcePage;
  final Rect crop;
  PageBackground copyWith({
    BackgroundKind? kind,
    int? color,
    PaperTheme? theme,
    bool? pdfBrightnessInverted,
    bool? pdfNotesHidden,
    Object? assetId = _notProvided,
    int? sourcePage,
    bool? markdownContinuous,
    Rect? crop,
  }) => PageBackground(
    kind: kind ?? this.kind,
    color: color ?? this.color,
    theme: theme ?? this.theme,
    pdfBrightnessInverted: pdfBrightnessInverted ?? this.pdfBrightnessInverted,
    pdfNotesHidden:
        (kind ?? this.kind) == BackgroundKind.pdf &&
        (pdfNotesHidden ?? this.pdfNotesHidden),
    assetId: identical(assetId, _notProvided)
        ? this.assetId
        : assetId as String?,
    sourcePage: sourcePage ?? this.sourcePage,
    markdownContinuous:
        (kind ?? this.kind) == BackgroundKind.markdown &&
        (markdownContinuous ?? this.markdownContinuous),
    markdownRange: (kind ?? this.kind) == BackgroundKind.markdown
        ? markdownRange
        : null,
    markdownStart: (kind ?? this.kind) == BackgroundKind.markdown
        ? markdownStart
        : null,
    markdownEnd: (kind ?? this.kind) == BackgroundKind.markdown
        ? markdownEnd
        : null,
    crop: crop ?? this.crop,
  );
  Map<String, dynamic> toJson() => {
    'kind': kind.name,
    'color': color,
    if (theme != PaperTheme.original) 'theme': theme.name,
    if (pdfBrightnessInverted) 'pdfBrightnessInverted': true,
    if (pdfNotesHidden) 'pdfNotesHidden': true,
    'assetId': assetId,
    'sourcePage': sourcePage,
    if (kind == BackgroundKind.markdown && markdownContinuous)
      'markdownContinuous': true,
    if (markdownRange case final r?)
      'markdownRange': [r.firstBlock, r.firstLine, r.lastBlock, r.endLine],
    if (markdownStart != null) 'markdownStart': markdownStart,
    if (markdownEnd != null) 'markdownEnd': markdownEnd,
    'crop': rectToJson(crop),
  };
  factory PageBackground.fromJson(Map<String, dynamic> j) {
    final sourcePage = j['sourcePage'] as int? ?? 0;
    if (sourcePage < 0 || sourcePage > 1000000) {
      throw const FormatException('底稿页码超出安全范围');
    }
    final kind = _enumValue(
      BackgroundKind.values,
      j['kind'],
      BackgroundKind.blank,
    );
    MarkdownRange? range;
    List<int>? offsets(String key) {
      final values = j[key];
      if (kind != BackgroundKind.markdown || values == null) return null;
      if (values is! List ||
          values.isEmpty ||
          values.length > 24 ||
          values.any((n) => n is! int || n < 0 || n > 400000)) {
        throw const FormatException('Markdown 分页位置无效');
      }
      return List<int>.unmodifiable(values.cast<int>());
    }

    if (kind == BackgroundKind.markdown) {
      final bounds = j['markdownRange'];
      if (bounds case [0, 0, 0, 0]) {
        range = emptyMarkdownRange;
      } else if (bounds case [int a, int b, int c, int d]
          when a >= 0 && b >= 0 && c >= a && d > 0 && (a < c || b < d)) {
        range = (firstBlock: a, firstLine: b, lastBlock: c, endLine: d);
      } else {
        throw const FormatException('Markdown 分页无效');
      }
    }
    return PageBackground(
      kind: kind,
      markdownRange: range,
      markdownStart: offsets('markdownStart'),
      markdownEnd: offsets('markdownEnd'),
      markdownContinuous:
          kind == BackgroundKind.markdown && j['markdownContinuous'] == true,
      color: j['color'] as int? ?? 0xfffffefa,
      theme: _enumValue(PaperTheme.values, j['theme'], PaperTheme.original),
      pdfBrightnessInverted: j['pdfBrightnessInverted'] as bool? ?? false,
      pdfNotesHidden: kind == BackgroundKind.pdf && j['pdfNotesHidden'] == true,
      assetId: j['assetId'] as String?,
      sourcePage: sourcePage,
      crop: cropFromJson(j['crop']),
    );
  }
}

/// A reusable plain-paper template, independent of page content and media.
class PaperStyle {
  PaperStyle({
    this.width = 595,
    this.height = 842,
    this.kind = BackgroundKind.blank,
    this.color = 0xfffffefa,
    this.theme = PaperTheme.original,
  }) {
    if (!width.isFinite ||
        !height.isFinite ||
        width < 1 ||
        height < 1 ||
        width > 20000 ||
        height > 20000) {
      throw const FormatException('纸张尺寸必须在 1–20000 之间');
    }
    if (kind.hasSource) {
      throw const FormatException('纸张模板只支持空白、横线、方格和点阵');
    }
    if (color < 0 || color > 0xffffffff) {
      throw const FormatException('纸张颜色无效');
    }
  }
  final double width, height;
  final BackgroundKind kind;
  final int color;
  final PaperTheme theme;

  PageBackground get background =>
      PageBackground(kind: kind, color: color, theme: theme);

  NotePage createPage({String? id, bool automaticBlank = false}) => NotePage(
    id: id ?? newId('page'),
    width: width,
    height: height,
    background: background,
    automaticBlank: automaticBlank,
  );

  NotePage applyTo(NotePage page) =>
      page.copyWith(width: width, height: height, background: background);

  factory PaperStyle.fromPage(NotePage page) => PaperStyle(
    width: page.width,
    height: page.sourceHeight,
    kind: page.background.kind.hasSource
        ? BackgroundKind.blank
        : page.background.kind,
    color: page.background.color,
    theme: page.background.theme,
  );

  Map<String, dynamic> toJson() => {
    'width': width,
    'height': height,
    'kind': kind.name,
    'color': color,
    if (theme != PaperTheme.original) 'theme': theme.name,
  };

  factory PaperStyle.fromJson(Map<String, dynamic> json) {
    for (final key in ['width', 'height']) {
      if (json.containsKey(key) &&
          (json[key] is! num || !(json[key] as num).isFinite)) {
        throw const FormatException('纸张尺寸必须是有限数值');
      }
    }
    if (json.containsKey('kind') &&
        (json['kind'] is! String ||
            !BackgroundKind.values.any((kind) => kind.name == json['kind']))) {
      throw const FormatException('纸张类型无效');
    }
    if (json.containsKey('theme') &&
        !PaperTheme.values.any((theme) => theme.name == json['theme'])) {
      throw const FormatException('纸张主题无效');
    }
    final color = json.containsKey('color') ? json['color'] : 0xfffffefa;
    if (color is! int) throw const FormatException('纸张颜色必须是 ARGB 整数');
    return PaperStyle(
      width: finiteNumber(json['width'], 595),
      height: finiteNumber(json['height'], 842),
      kind: _enumValue(
        BackgroundKind.values,
        json['kind'],
        BackgroundKind.blank,
      ),
      color: color,
      theme: _enumValue(PaperTheme.values, json['theme'], PaperTheme.original),
    );
  }
}

class NotePage {
  NotePage({
    required this.id,
    this.width = 595,
    this.height = 842,
    this.background = const PageBackground(),
    List<NoteObject> objects = const [],
    this.bookmarked = false,
    this.label = '',
    this.automaticBlank = false,
    List<PaperFace> faces = const [],
    this.activeFace = 0,
    List<PaperFold> folds = const [],
  }) : objects = _freeze(objects),
       faces = faces.isEmpty ? const [] : _freeze(faces),
       folds = folds.isEmpty ? const [] : _freeze(folds) {
    _validatePaper();
  }
  final String id;
  final double width, height;
  final PageBackground background;
  final List<NoteObject> objects;
  final List<PaperFace> faces;
  final int activeFace;
  final List<PaperFold> folds;
  double get sourceHeight {
    if (folds.isEmpty) return height;
    var extra = 0.0;
    for (final fold in folds) {
      if (!fold.collapsed) extra += fold.extent;
    }
    return height - extra;
  }
  List<NoteObject>? _stored;
  List<NoteObject> get storedObjects => faces.isEmpty && folds.isEmpty
      ? objects
      : _stored ??= List.unmodifiable([
          ...objects,
          for (final face in faces) ...face.objects,
          for (final fold in folds)
            for (final entries in fold.hidden.values)
              for (final entry in entries) entry.object,
        ]);

  NotePage mapStoredObjects(NoteObject Function(NoteObject) transform) =>
      withStoredObjects(storedObjects.map(transform).toList());

  NotePage withStoredObjects(List<NoteObject> stored) =>
      NotePage.fromStorageFields(toJsonFields(), stored);

  void _validatePaper() {
    if (faces.isEmpty && folds.isEmpty && activeFace == 0) return;
    if (activeFace < 0 ||
        (faces.isEmpty ? activeFace != 0 : activeFace >= faces.length)) {
      throw const FormatException('活动纸面无效');
    }
    final ids = faces.map((f) => f.id).toSet();
    if (ids.length != faces.length ||
        (faces.isNotEmpty && faces[activeFace].objects.isNotEmpty)) {
      throw const FormatException('纸面标识重复或活动纸面重复保存正文');
    }
    final foldIds = <String>{};
    var last = -1.0;
    final originalHeight = sourceHeight;
    for (final fold in folds) {
      if (!foldIds.add(fold.id) ||
          fold.y <= last ||
          fold.y > originalHeight ||
          fold.hidden.keys.any(
            (id) => faces.isEmpty ? id != 'base' : !ids.contains(id),
          )) {
        throw const FormatException('折痕顺序、位置或纸面引用无效');
      }
      last = fold.y;
    }
    if (!originalHeight.isFinite || originalHeight < 1) {
      throw const FormatException('原纸高度无效');
    }
  }

  final bool bookmarked;
  final String label;

  /// Rebuildable writing space at the end of a continuous notebook. Once used,
  /// a page becomes permanent; its ID and local object coordinates never change.
  final bool automaticBlank;
  Size get size => Size(width, height);
  Size get sourceSize => Size(width, sourceHeight);
  bool get isBlank => faces.isEmpty && folds.isEmpty
      ? objects.isEmpty && !background.kind.hasSource
      : objects.isEmpty &&
            faces.every((f) => f.objects.isEmpty) &&
            folds.every(
              (f) => f.hidden.values.every((entries) => entries.isEmpty),
            ) &&
            !background.kind.hasSource;

  // Only immutable references. Normal writing reuses this index instead of
  // scanning all earlier pen strokes for image placement and attachments.
  ({List<NoteObject> images, Set<String> assets})? _media;
  List<NoteObject> get images => (_media ??= _indexMedia()).images;
  Set<String> get assetIds => (_media ??= _indexMedia()).assets;

  ({List<NoteObject> images, Set<String> assets}) _indexMedia() {
    final images = <NoteObject>[];
    final assets = <String>{?background.assetId};
    for (final object in objects) {
      if (object.type == ObjectType.image) images.add(object);
      if (object.assetId case final id?) assets.add(id);
    }
    if (faces.isNotEmpty || folds.isNotEmpty) {
      for (final face in faces) {
        for (final object in face.objects) {
          if (object.assetId case final id?) assets.add(id);
        }
      }
      for (final fold in folds) {
        for (final entries in fold.hidden.values) {
          for (final entry in entries) {
            if (entry.object.assetId case final id?) assets.add(id);
          }
        }
      }
    }
    return (
      images: List.unmodifiable(images),
      assets: Set.unmodifiable(assets),
    );
  }

  NotePage appendObjects(List<NoteObject> additions) {
    final next = copyWith(objects: _FrozenList.append(objects, additions));
    if (additions.every(
      (o) => o.assetId == null && o.type != ObjectType.image,
    )) {
      next._media = _media;
    }
    return next;
  }

  NotePage copyWith({
    String? id,
    double? width,
    double? height,
    PageBackground? background,
    List<NoteObject>? objects,
    bool? bookmarked,
    String? label,
    bool? automaticBlank,
    List<PaperFace>? faces,
    int? activeFace,
    List<PaperFold>? folds,
  }) {
    final next = NotePage(
      id: id ?? this.id,
      width: width ?? this.width,
      height: height ?? this.height,
      background: background ?? this.background,
      objects: objects ?? this.objects,
      bookmarked: bookmarked ?? this.bookmarked,
      label: label ?? this.label,
      automaticBlank: automaticBlank ?? this.automaticBlank,
      faces: faces ?? this.faces,
      activeFace: activeFace ?? this.activeFace,
      folds: folds ?? this.folds,
    );
    if (identical(next.objects, this.objects) &&
        identical(next.faces, this.faces) &&
        identical(next.folds, this.folds) &&
        next.background.assetId == this.background.assetId) {
      next._media = _media;
    }
    return next;
  }

  NotePage clone() {
    final groups = <String, String>{};
    return mapStoredObjects(
      (o) => o.copyWith(
        id: newId('object'),
        groupId: o.groupId == null
            ? null
            : groups.putIfAbsent(o.groupId!, () => newId('group')),
      ),
    ).copyWith(id: newId('page'), automaticBlank: false);
  }

  Map<String, dynamic> toJson() =>
      toJsonFields(objects: storedObjects.map((o) => o.toJson()).toList());

  /// Omit objects for split records; preserve field order for streaming JSON.
  Map<String, dynamic> toJsonFields({List<Map<String, dynamic>>? objects}) => {
    'id': id,
    'width': width,
    'height': height,
    'background': background.toJson(),
    if (objects != null)
      'objects': faces.isEmpty && folds.isEmpty
          ? objects
          : {'paper': _paperTopology(this), 'items': objects},
    'bookmarked': bookmarked,
    'label': label,
    if (automaticBlank) 'automaticBlank': true,
    if (objects == null && (faces.isNotEmpty || folds.isNotEmpty))
      'paper': _paperTopology(this),
  };
  factory NotePage.fromJson(Map<String, dynamic> j) {
    final raw = j['objects'];
    final fields = raw is Map ? {...j, 'paper': raw['paper']} : j;
    if (raw is Map && (raw['paper'] is! Map || raw['items'] is! List)) {
      throw const FormatException('纸面对象组无效');
    }
    final objects = ((raw is Map ? raw['items'] : raw) as List? ?? [])
        .map((o) => NoteObject.fromJson(Map<String, dynamic>.from(o as Map)))
        .toList();
    return NotePage.fromStorageFields(fields, objects);
  }

  factory NotePage.fromStorageFields(
    Map<String, dynamic> j,
    List<NoteObject> stored, {
    bool metadataOnly = false,
  }) {
    final w = finiteNumber(j['width'], 595), h = finiteNumber(j['height'], 842);
    if (w < 1 || h < 1 || w > 20000 || h > 20000) {
      throw const FormatException('页面尺寸无效');
    }
    if (stored.map((o) => o.id).toSet().length != stored.length) {
      throw const FormatException('页面包含重复对象 ID');
    }
    final paper = _readPaper(j['paper'], stored, metadataOnly: metadataOnly);
    return NotePage(
      id: j['id'] as String,
      width: w,
      height: h,
      background: PageBackground.fromJson(
        Map<String, dynamic>.from(j['background'] as Map? ?? {}),
      ),
      objects: paper.objects,
      faces: paper.faces,
      activeFace: paper.activeFace,
      folds: paper.folds,
      bookmarked: j['bookmarked'] as bool? ?? false,
      label: j['label'] as String? ?? '',
      automaticBlank: j['automaticBlank'] as bool? ?? false,
    );
  }
}

/// Immutable outline node anchored to a stable page identity.
class NoteChapter {
  NoteChapter({
    required this.id,
    required this.title,
    required this.pageId,
    this.manual = false,
    List<NoteChapter> children = const [],
  }) : children = _freeze(children) {
    if (id.trim().isEmpty || title.trim().isEmpty || pageId.trim().isEmpty) {
      throw const FormatException('章节标识、标题和页面不能为空');
    }
  }
  final String id, title, pageId;

  /// A user-defined anchor stays on its sheet when the source reflows.
  final bool manual;
  final List<NoteChapter> children;
  NoteChapter copyWith({
    String? id,
    String? title,
    String? pageId,
    bool? manual,
    List<NoteChapter>? children,
  }) => NoteChapter(
    id: id ?? this.id,
    title: title ?? this.title,
    pageId: pageId ?? this.pageId,
    manual: manual ?? this.manual,
    children: children ?? this.children,
  );
  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'pageId': pageId,
    if (manual) 'manual': true,
    if (children.isNotEmpty)
      'children': children.map((c) => c.toJson()).toList(),
  };

  /// Already typed outlines are validated in place on save. Only a reader of
  /// JSON needs to construct a new tree.
  static List<NoteChapter> parseList(Object? value, Set<String> pageIds) {
    final ids = <String>{};
    var count = 0;
    List<NoteChapter> parse(Object? raw, int depth) {
      if (raw == null) return const [];
      if (raw is! List || depth > 64) {
        throw const FormatException('章节结构无效或嵌套过深');
      }
      void claim(String id, String pageId) {
        if (++count > 10000) throw const FormatException('章节数量或结构无效');
        if (!ids.add(id) || !pageIds.contains(pageId)) {
          throw const FormatException('章节标识重复或目标页面无效');
        }
      }

      if (raw is List<NoteChapter>) {
        for (final chapter in raw) {
          claim(chapter.id, chapter.pageId);
          if (chapter.children.isNotEmpty) parse(chapter.children, depth + 1);
        }
        return _freeze(raw);
      }
      final parsed = <NoteChapter>[];
      for (final item in raw) {
        if (item is! Map) throw const FormatException('章节数量或结构无效');
        final id = item['id'], title = item['title'], pageId = item['pageId'];
        if (id is! String || title is! String || pageId is! String) {
          throw const FormatException('章节标识重复或目标页面无效');
        }
        claim(id, pageId);
        parsed.add(
          NoteChapter(
            id: id,
            title: title,
            pageId: pageId,
            manual: item['manual'] == true,
            children: parse(item['children'], depth + 1),
          ),
        );
      }
      return _freeze(parsed);
    }

    return parse(value, 0);
  }
}

enum NotebookKind {
  note,
  template,
  material;

  static NotebookKind parse(Object? value) => values.firstWhere(
    (kind) => kind.name == value,
    orElse: () => throw FormatException('不支持的笔记类别：$value'),
  );
}

/// Shared document identity and outline, independent of which pages are loaded.
abstract class NotebookHeader {
  NotebookHeader({
    required this.id,
    required this.title,
    this.kind = NotebookKind.note,
    this.scratchpadMode = false,
    this.folderId,
    DateTime? createdAt,
    DateTime? updatedAt,
    List<NoteChapter> chapters = const [],
    this.chaptersCleared = false,
    this.pinned = false,
    this.favorite = false,
    this.deletedAt,
    this.schemaVersion = documentSchemaVersion,
    this.newPageStyle,
    double? pageGap,
  }) : pageGap = _parsePageGap(pageGap),
       createdAt = createdAt ?? DateTime.now().toUtc(),
       updatedAt = updatedAt ?? DateTime.now().toUtc(),
       chapters = _freeze(chapters);
  final String id, title;
  final NotebookKind kind;
  final bool scratchpadMode;
  final String? folderId;
  final DateTime createdAt, updatedAt;
  final List<NoteChapter> chapters;
  // An explicit empty list records that an outline was deliberately cleared.
  // Older PDFs imported before outline support have no such field.
  final bool chaptersCleared;
  final bool pinned, favorite;
  final DateTime? deletedAt;
  final int schemaVersion;
  final PaperStyle? newPageStyle;

  /// Null follows the automatic spacing of each adjacent page pair.
  final double? pageGap;

  static double? _parsePageGap(Object? value) {
    if (value == null) return null;
    if (value is! num || !value.isFinite || value < 0 || value > 120) {
      throw const FormatException('页面间距必须在 0–120 pt 之间');
    }
    return value.toDouble();
  }

  NotebookHeader.fromMetadata(
    Map<String, dynamic> metadata,
    Set<String> pageIds,
  ) : pageGap = _parsePageGap(metadata['pageGap']),
      schemaVersion = metadata['schemaVersion'] as int? ?? 1,
      id = metadata['id'] as String,
      title = metadata['title'] as String,
      kind = metadata.containsKey('kind')
          ? NotebookKind.parse(metadata['kind'])
          : NotebookKind.note,
      scratchpadMode = metadata['scratchpadMode'] as bool? ?? false,
      folderId = metadata['folderId'] as String?,
      createdAt = DateTime.parse(metadata['createdAt'] as String).toUtc(),
      updatedAt = DateTime.parse(metadata['updatedAt'] as String).toUtc(),
      deletedAt = metadata['deletedAt'] == null
          ? null
          : DateTime.parse(metadata['deletedAt'] as String).toUtc(),
      pinned = metadata['pinned'] as bool? ?? false,
      favorite = metadata['favorite'] as bool? ?? false,
      newPageStyle = metadata['newPageStyle'] == null
          ? null
          : PaperStyle.fromJson(
              Map<String, dynamic>.from(metadata['newPageStyle'] as Map),
            ),
      chaptersCleared = (metadata['chapters'] as List?)?.isEmpty == true,
      chapters = _freeze(NoteChapter.parseList(metadata['chapters'], pageIds)) {
    if (schemaVersion != documentSchemaVersion) {
      throw FormatException('不支持的笔记格式版本 $schemaVersion，请升级应用');
    }
  }

  NotebookHeader.copy(
    NotebookHeader source, {
    String? title,
    NotebookKind? kind,
    bool? scratchpadMode,
    Object? folderId = _notProvided,
    DateTime? updatedAt,
    bool? pinned,
    bool? favorite,
    Object? deletedAt = _notProvided,
  }) : id = source.id,
       title = title ?? source.title,
       kind = kind ?? source.kind,
       scratchpadMode = scratchpadMode ?? source.scratchpadMode,
       folderId = identical(folderId, _notProvided)
           ? source.folderId
           : folderId as String?,
       createdAt = source.createdAt.toUtc(),
       updatedAt = (updatedAt ?? source.updatedAt).toUtc(),
       deletedAt = identical(deletedAt, _notProvided)
           ? source.deletedAt?.toUtc()
           : (deletedAt as DateTime?)?.toUtc(),
       pinned = pinned ?? source.pinned,
       favorite = favorite ?? source.favorite,
       pageGap = source.pageGap,
       newPageStyle = source.newPageStyle,
       chapters = source.chapters,
       chaptersCleared = source.chaptersCleared,
       schemaVersion = source.schemaVersion;
}

class Notebook extends NotebookHeader {
  Notebook({
    required super.id,
    required super.title,
    super.kind,
    super.scratchpadMode,
    super.folderId,
    super.createdAt,
    super.updatedAt,
    List<NotePage> pages = const [],
    super.chapters,
    super.chaptersCleared,
    super.pinned,
    super.favorite,
    super.deletedAt,
    super.schemaVersion,
    super.newPageStyle,
    super.pageGap,
  }) : pages = _freeze(pages);

  /// The header already validated the complete outline. A partial opening must
  /// retain chapters on pages whose bodies have not yet been loaded.
  Notebook.withPages(super.header, List<NotePage> pages)
    : pages = _freeze(pages),
      super.copy();

  final List<NotePage> pages;

  void validateMetadata() {
    if (schemaVersion != documentSchemaVersion) {
      throw FormatException('不支持的笔记格式版本 $schemaVersion，请升级应用');
    }
    NoteChapter.parseList(chapters, _pageIds(pages));
  }

  factory Notebook.blank({
    String title = '窗边一页',
    String? folderId,
    PageBackground background = const PageBackground(),
    double width = 595,
    double height = 842,
  }) => Notebook(
    id: newId('note'),
    title: title,
    folderId: folderId,
    newPageStyle: PaperStyle.fromPage(
      NotePage(id: '', width: width, height: height, background: background),
    ),
    pages: [
      NotePage(
        id: newId('page'),
        width: width,
        height: height,
        background: background,
      ),
    ],
  );
  Notebook withPage(int index, NotePage page) =>
      copyWith(pages: _FrozenList.replace(pages, index, page));

  Notebook copyWith({
    String? id,
    String? title,
    NotebookKind? kind,
    bool? scratchpadMode,
    Object? folderId = _notProvided,
    DateTime? createdAt,
    DateTime? updatedAt,
    List<NotePage>? pages,
    List<NoteChapter>? chapters,
    bool? pinned,
    bool? favorite,
    Object? deletedAt = _notProvided,
    Object? newPageStyle = _notProvided,
    Object? pageGap = _notProvided,
  }) => Notebook(
    id: id ?? this.id,
    title: title ?? this.title,
    kind: kind ?? this.kind,
    scratchpadMode: scratchpadMode ?? this.scratchpadMode,
    folderId: identical(folderId, _notProvided)
        ? this.folderId
        : folderId as String?,
    createdAt: createdAt ?? this.createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    pages: pages ?? this.pages,
    chapters: chapters ?? this.chapters,
    chaptersCleared: chapters == null
        ? chaptersCleared
        : chapters.isEmpty && (chaptersCleared || this.chapters.isNotEmpty),
    pinned: pinned ?? this.pinned,
    favorite: favorite ?? this.favorite,
    deletedAt: identical(deletedAt, _notProvided)
        ? this.deletedAt
        : deletedAt as DateTime?,
    schemaVersion: schemaVersion,
    pageGap: identical(pageGap, _notProvided)
        ? this.pageGap
        : NotebookHeader._parsePageGap(pageGap),
    newPageStyle: identical(newPageStyle, _notProvided)
        ? this.newPageStyle
        : newPageStyle as PaperStyle?,
  );
  Map<String, dynamic> toJson() =>
      toJsonFields(pages: pages.map((p) => p.toJson()).toList());

  /// Omit pages for split records; preserve field order for streaming JSON.
  Map<String, dynamic> toJsonFields({List<Map<String, dynamic>>? pages}) => {
    'schemaVersion': schemaVersion,
    if (kind != NotebookKind.note) 'kind': kind.name,
    if (scratchpadMode) 'scratchpadMode': true,
    if (pageGap != null) 'pageGap': pageGap,
    if (chapters.isNotEmpty || chaptersCleared)
      'chapters': chapters.map((c) => c.toJson()).toList(),
    if (newPageStyle != null) 'newPageStyle': newPageStyle!.toJson(),
    'id': id,
    'title': title,
    'folderId': folderId,
    'createdAt': createdAt.toIso8601String(),
    'updatedAt': updatedAt.toIso8601String(),
    'pages': ?pages,
    'pinned': pinned,
    'favorite': favorite,
    'deletedAt': deletedAt?.toIso8601String(),
  };
  factory Notebook.fromJson(Map<String, dynamic> j) {
    final pages = (j['pages'] as List? ?? [])
        .map((p) => NotePage.fromJson(Map<String, dynamic>.from(p as Map)))
        .toList();
    return Notebook._read(j, pages, _pageIds(pages));
  }

  /// Metadata and already decoded immutable pages share one validation path.
  /// Incremental storage must not serialize all points just to rebuild metadata.
  factory Notebook.fromMetadata(Map<String, dynamic> j, List<NotePage> pages) {
    final loaded = _pageIds(pages);
    final all = (j['pageIds'] as List?)?.cast<String>().toSet();
    return Notebook._read(j, pages, all ?? loaded);
  }

  Notebook._read(super.metadata, List<NotePage> loaded, super.ids)
    : pages = _freeze(loaded),
      super.fromMetadata();

  static Set<String> _pageIds(List<NotePage> pages) {
    final ids = pages.map((p) => p.id).toSet();
    if (pages.isEmpty || ids.length != pages.length) {
      throw const FormatException('笔记需要至少一页且页面 ID 不能重复');
    }
    return ids;
  }
}
