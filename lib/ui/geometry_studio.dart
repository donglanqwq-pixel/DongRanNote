import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../core/geometry_studio.dart';
import '../core/models.dart';
import '../core/paper_appearance.dart';
import 'note_dialog.dart';
import 'note_dialog_route.dart';

Future<List<NoteObject>?> showGeometryStudio(
  BuildContext context, {
  required Size extent,
  required PageBackground background,
}) => showNoteDialog<List<NoteObject>>(
  context: context,
  builder: (_) => _GeometryStudio(extent: extent, background: background),
);

class _GeometryStudio extends StatefulWidget {
  const _GeometryStudio({required this.extent, required this.background});
  final Size extent;
  final PageBackground background;

  @override
  State<_GeometryStudio> createState() => _GeometryStudioState();
}

class _GeometryStudioState extends State<_GeometryStudio> {
  final _revision = ValueNotifier(0);
  final _function = TextEditingController(text: 'sin(x)');
  final _study = GeometryStudioState();
  String? _error;

  void _redraw() => _revision.value++;

  @override
  void dispose() {
    _revision.dispose();
    _function.dispose();
    super.dispose();
  }

  bool get _dark =>
      Color(paperDisplayColor(widget.background)).computeLuminance() < .4;

  void _reset() {
    final defaults = GeometryStudioState();
    setState(() {
      switch (_study.study) {
        case GeometryStudy.triangle:
          _study.triangle.setAll(0, defaults.triangle);
        case GeometryStudy.circleLine:
          _study.line.setAll(0, defaults.line);
        case GeometryStudy.transform:
          _study.basis.setAll(0, defaults.basis);
        case GeometryStudy.parabola:
          _study.a = defaults.a;
          _study.h = defaults.h;
          _study.k = defaults.k;
        case GeometryStudy.function:
          _study.expression = defaults.expression;
          _study.functionSource = defaults.functionSource;
          _function.text = _study.functionSource;
          _error = null;
      }
    });
    _redraw();
  }

  Widget _parameter(String name, double value, ValueChanged<double> change) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('$name = ${value.toStringAsFixed(1)}'),
          Slider(
            key: ValueKey('geometry-parameter-$name'),
            value: value,
            min: -3,
            max: 3,
            divisions: 60,
            semanticFormatterCallback: (value) =>
                '$name ${value.toStringAsFixed(1)}',
            onChanged: (value) {
              setState(() => change(value));
              _redraw();
            },
          ),
        ],
      );

  Widget _controls() => switch (_study.study) {
    GeometryStudy.parabola => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text('y = a(x − h)² + k'),
        const SizedBox(height: 12),
        _parameter('a', _study.a, (value) => _study.a = value),
        _parameter('h', _study.h, (value) => _study.h = value),
        _parameter('k', _study.k, (value) => _study.k = value),
      ],
    ),
    GeometryStudy.function => TextField(
      key: const ValueKey('geometry-function-input'),
      controller: _function,
      maxLength: 256,
      minLines: 1,
      maxLines: 4,
      autocorrect: false,
      decoration: InputDecoration(
        labelText: 'y =',
        hintText: 'sin(x) + x^2 / 4',
        errorText: _error,
        errorMaxLines: 4,
        counterText: '',
      ),
      onChanged: (source) {
        try {
          final expression = GeometryExpression(source);
          setState(() {
            _study.expression = expression;
            _study.functionSource = source;
            _error = null;
          });
          _redraw();
        } on FormatException catch (error) {
          setState(() => _error = error.message);
        }
      },
    ),
    _ => const SizedBox.shrink(),
  };

  @override
  Widget build(BuildContext context) {
    return NoteDialog(
      title: '动态几何',
      width: 960,
      titleTrailing: IconButton(
        tooltip: '重置图形',
        icon: const Icon(LucideIcons.rotateCcw, size: 20),
        onPressed: _reset,
      ),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final study in GeometryStudy.values)
                ChoiceChip(
                  label: Text(study.label),
                  showCheckmark: false,
                  selected: study == _study.study,
                  onSelected: (_) {
                    setState(() => _study.study = study);
                    _redraw();
                  },
                ),
            ],
          ),
          const SizedBox(height: 16),
          LayoutBuilder(
            builder: (context, constraints) {
              final hasControls =
                  _study.study == GeometryStudy.parabola ||
                  _study.study == GeometryStudy.function;
              final wide = constraints.maxWidth >= 680 && hasControls;
              final plotWidth = wide
                  ? constraints.maxWidth - 252
                  : constraints.maxWidth;
              final plot = SizedBox(
                height: math.max(
                  MediaQuery.textScalerOf(context).scale(208),
                  math.min(440, plotWidth * .8),
                ),
                child: RepaintBoundary(
                  child: AnimatedBuilder(
                    animation: _revision,
                    builder: (context, _) => _GeometryPlot(
                      study: _study,
                      diagram: _study.diagram(dark: _dark),
                      paper: Color(paperDisplayColor(widget.background)),
                      onChanged: _redraw,
                    ),
                  ),
                ),
              );
              if (wide) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: plot),
                    const SizedBox(width: 24),
                    SizedBox(width: 228, child: _controls()),
                  ],
                );
              }
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  plot,
                  if (hasControls) ...[const SizedBox(height: 16), _controls()],
                ],
              );
            },
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton.icon(
          onPressed: _study.study == GeometryStudy.function && _error != null
              ? null
              : () => Navigator.of(context)
                    .pop(_study.diagram(dark: _dark).objects(widget.extent)),
          icon: const Icon(LucideIcons.plus, size: 18),
          label: const Text('插入图形'),
        ),
      ],
    );
  }
}

class _GeometryPlot extends StatelessWidget {
  const _GeometryPlot({
    required this.study,
    required this.diagram,
    required this.paper,
    required this.onChanged,
  });
  final GeometryStudioState study;
  final GeometryDiagram diagram;
  final Color paper;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final scale =
          math.min(constraints.maxWidth / 10, constraints.maxHeight / 8) * .9;
      final origin = Offset(
        (constraints.maxWidth - 10 * scale) / 2,
        (constraints.maxHeight - 8 * scale) / 2,
      );
      Offset project(Offset p) =>
          origin + Offset((p.dx + 5) * scale, (4 - p.dy) * scale);
      void move(int index, Offset delta) {
        study.moveHandle(index, study.handles[index] + delta);
        onChanged();
      }

      return ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: ColoredBox(
          color: paper,
          child: Semantics(
            container: true,
            label: diagram.labels.map((label) => label.text).join('；'),
            child: Stack(
              key: const ValueKey('geometry-plot'),
              children: [
                Positioned.fill(
                  child: CustomPaint(
                    painter: _GeometryPainter(
                      diagram,
                      scale,
                      origin,
                      MediaQuery.textScalerOf(context),
                      DefaultTextStyle.of(context).style,
                      paper,
                      [
                        ...study.handles,
                        if (study.study == GeometryStudy.circleLine)
                          ...geometryLineCircle(study.line[0], study.line[1]),
                      ],
                    ),
                  ),
                ),
                for (var i = 0; i < study.handles.length; i++)
                  Positioned(
                    left: project(study.handles[i]).dx - 22,
                    top: project(study.handles[i]).dy - 22,
                    width: 44,
                    height: 44,
                    child: _GeometryHandle(
                      key: ValueKey('geometry-handle-$i'),
                      label: study.handleName(i),
                      position: study.handles[i],
                      color: i == 1
                          ? const Color(0xffc77c32)
                          : const Color(0xff3b82f6),
                      paper: paper,
                      onMove: (delta) => move(i, delta),
                      onDrag: (delta) =>
                          move(i, Offset(delta.dx / scale, -delta.dy / scale)),
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

class _GeometryHandle extends StatefulWidget {
  const _GeometryHandle({
    super.key,
    required this.label,
    required this.position,
    required this.color,
    required this.paper,
    required this.onMove,
    required this.onDrag,
  });
  final String label;
  final Offset position;
  final Color color, paper;
  final ValueChanged<Offset> onMove, onDrag;

  @override
  State<_GeometryHandle> createState() => _GeometryHandleState();
}

class _GeometryHandleState extends State<_GeometryHandle> {
  final _focus = FocusNode();
  bool _focused = false;

  String _value(Offset position) {
    final p = geometryClampHandle(position);
    return '${p.dx.toStringAsFixed(2)}, ${p.dy.toStringAsFixed(2)}';
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Semantics(
    label: widget.label,
    value: _value(widget.position),
    increasedValue: _value(widget.position + const Offset(.1, 0)),
    decreasedValue: _value(widget.position + const Offset(-.1, 0)),
    onIncrease: () => widget.onMove(const Offset(.1, 0)),
    onDecrease: () => widget.onMove(const Offset(-.1, 0)),
    child: Focus(
      focusNode: _focus,
      onFocusChange: (value) => setState(() => _focused = value),
      onKeyEvent: (_, event) {
        if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
          return KeyEventResult.ignored;
        }
        final delta = switch (event.logicalKey) {
          LogicalKeyboardKey.arrowLeft => const Offset(-.1, 0),
          LogicalKeyboardKey.arrowRight => const Offset(.1, 0),
          LogicalKeyboardKey.arrowUp => const Offset(0, .1),
          LogicalKeyboardKey.arrowDown => const Offset(0, -.1),
          _ => null,
        };
        if (delta == null) return KeyEventResult.ignored;
        widget.onMove(delta);
        return KeyEventResult.handled;
      },
      child: MouseRegion(
        cursor: SystemMouseCursors.grab,
        child: MediaQuery(
          data: MediaQuery.of(context).copyWith(
            gestureSettings: const DeviceGestureSettings(touchSlop: 3),
          ),
          child: GestureDetector(
            dragStartBehavior: DragStartBehavior.down,
            behavior: HitTestBehavior.opaque,
            onTap: _focus.requestFocus,
            onPanStart: (_) => _focus.requestFocus(),
            onPanUpdate: (details) => widget.onDrag(details.delta),
            child: Center(
              child: Container(
                width: _focused ? 18 : 14,
                height: _focused ? 18 : 14,
                decoration: BoxDecoration(
                  color: widget.paper,
                  shape: BoxShape.circle,
                  border: Border.all(color: widget.color, width: 3),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

class _GeometryPainter extends CustomPainter {
  const _GeometryPainter(
    this.diagram,
    this.scale,
    this.origin,
    this.textScaler,
    this.textStyle,
    this.paper,
    this.markers,
  );
  final GeometryDiagram diagram;
  final double scale;
  final Offset origin;
  final TextScaler textScaler;
  final TextStyle textStyle;
  final Color paper;
  final List<Offset> markers;

  Offset project(Offset p) =>
      origin + Offset((p.dx + 5) * scale, (4 - p.dy) * scale);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round;
    for (final trace in diagram.traces) {
      if (trace.points.length < 2) continue;
      paint
        ..color = Color(trace.color)
        ..strokeWidth = trace.width;
      final path = Path()
        ..moveTo(
          project(trace.points.first).dx,
          project(trace.points.first).dy,
        );
      for (final p in trace.points.skip(1)) {
        final point = project(p);
        path.lineTo(point.dx, point.dy);
      }
      canvas.drawPath(path, paint);
    }
    final occupied = <Rect>[
      for (final marker in markers)
        Rect.fromCircle(center: project(marker), radius: 12),
    ];
    for (final label in diagram.labels) {
      final text = TextPainter(
        text: TextSpan(
          text: label.text,
          style: textStyle.copyWith(color: Color(label.color), fontSize: 14),
        ),
        textScaler: textScaler,
        textDirection: TextDirection.ltr,
        maxLines: 2,
        ellipsis: '…',
      )..layout(maxWidth: math.max(1, size.width - 16));
      final p = project(label.position);
      final preferred = Offset(
        (p.dx - text.width * label.anchor.dx).clamp(
          8,
          math.max(8, size.width - text.width - 8),
        ),
        label.heading
            ? 8
            : (p.dy - text.height * label.anchor.dy).clamp(
                8,
                math.max(8, size.height - text.height - 8),
              ),
      );
      // Labels keep their natural font size. Try nearby placements first,
      // then free rows of the paper rather than stacking clamped labels.
      final candidates = <Offset>[
        preferred,
        preferred.translate(0, -text.height - 12),
        preferred.translate(0, text.height + 12),
        for (
          double y = 8;
          y + text.height <= size.height - 8;
          y += text.height + 8
        )
          for (final x in [8.0, math.max(8.0, size.width - text.width - 8)])
            Offset(x, y),
      ];
      var placement = preferred;
      for (final candidate in candidates) {
        final box = candidate & text.size;
        if (box.left < 8 ||
            box.top < 8 ||
            box.right > size.width - 7 ||
            box.bottom > size.height - 7) {
          continue;
        }
        if (occupied.every((other) => !other.overlaps(box.inflate(4)))) {
          placement = candidate;
          break;
        }
      }
      final box = placement & text.size;
      occupied.add(box);
      canvas.drawRRect(
        RRect.fromRectAndRadius(box.inflate(3), const Radius.circular(3)),
        Paint()..color = paper.withValues(alpha: .94),
      );
      text.paint(canvas, placement);
      text.dispose();
    }
  }

  @override
  bool shouldRepaint(_GeometryPainter oldDelegate) =>
      diagram != oldDelegate.diagram ||
      scale != oldDelegate.scale ||
      origin != oldDelegate.origin ||
      textScaler != oldDelegate.textScaler ||
      textStyle != oldDelegate.textStyle ||
      paper != oldDelegate.paper;
}
