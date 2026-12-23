import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Local HSV selection. Hue is retained when white/black is selected, so moving
/// the brightness/saturation controls can recover the intended color.
class ColorWheel extends StatefulWidget {
  const ColorWheel({super.key, required this.color, required this.onChanged});
  final Color color;
  final ValueChanged<Color> onChanged;

  @override
  State<ColorWheel> createState() => _ColorWheelState();
}

class _ColorWheelState extends State<ColorWheel> {
  late HSVColor hsv = HSVColor.fromColor(widget.color);
  Color? emitted;

  @override
  void didUpdateWidget(ColorWheel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.color != oldWidget.color) {
      if (widget.color != emitted) {
        final incoming = HSVColor.fromColor(widget.color);
        hsv = incoming.saturation == 0 ? incoming.withHue(hsv.hue) : incoming;
      }
      emitted = null;
    }
  }

  void change(HSVColor value) {
    setState(() => hsv = value);
    emitted = value.toColor();
    widget.onChanged(emitted!);
  }

  void point(Offset position, double size) {
    final delta = position - Offset(size / 2, size / 2);
    final hue = (math.atan2(delta.dy, delta.dx) * 180 / math.pi + 360) % 360;
    change(
      hsv
          .withHue(hue)
          .withSaturation((delta.distance / (size / 2)).clamp(0, 1)),
    );
  }

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      LayoutBuilder(
        builder: (context, constraints) {
          final size = math.min(200.0, constraints.maxWidth);
          return Semantics(
            label: '色轮',
            value: '色相 ${hsv.hue.round()}°',
            increasedValue: '色相 ${((hsv.hue + 5) % 360).round()}°',
            decreasedValue: '色相 ${((hsv.hue - 5 + 360) % 360).round()}°',
            onIncrease: () => change(hsv.withHue((hsv.hue + 5) % 360)),
            onDecrease: () => change(hsv.withHue((hsv.hue - 5 + 360) % 360)),
            child: GestureDetector(
              key: const ValueKey('color-wheel'),
              onTapDown: (e) => point(e.localPosition, size),
              onPanStart: (e) => point(e.localPosition, size),
              onPanUpdate: (e) => point(e.localPosition, size),
              child: RepaintBoundary(
                child: CustomPaint(
                  size: Size.square(size),
                  painter: _WheelPainter(hsv),
                ),
              ),
            ),
          );
        },
      ),
      const SizedBox(height: 8),
      Text('饱和度 ${(hsv.saturation * 100).round()}%'),
      Slider(
        key: const ValueKey('color-saturation'),
        value: hsv.saturation,
        semanticFormatterCallback: (v) => '饱和度 ${(v * 100).round()}%',
        onChanged: (v) => change(hsv.withSaturation(v)),
      ),
      Text('明度 ${(hsv.value * 100).round()}%'),
      Slider(
        key: const ValueKey('color-value'),
        value: hsv.value,
        semanticFormatterCallback: (v) => '明度 ${(v * 100).round()}%',
        onChanged: (v) => change(hsv.withValue(v)),
      ),
    ],
  );
}

class _WheelPainter extends CustomPainter {
  const _WheelPainter(this.hsv);
  final HSVColor hsv;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.width / 2;
    final rect = Offset.zero & size;
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..shader = SweepGradient(
          colors: [
            for (var i = 0; i <= 6; i++)
              HSVColor.fromAHSV(1, i * 60.0, 1, hsv.value).toColor(),
          ],
        ).createShader(rect),
    );
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..shader = RadialGradient(
          colors: [
            HSVColor.fromAHSV(1, 0, 0, hsv.value).toColor(),
            Colors.transparent,
          ],
        ).createShader(rect),
    );
    final angle = hsv.hue * math.pi / 180;
    final marker =
        center +
        Offset(math.cos(angle), math.sin(angle)) * hsv.saturation * radius;
    // Inset drawing is not necessary: the surrounding dialog reserves 8px.
    canvas.drawCircle(
      marker,
      6,
      Paint()
        ..color = Colors.black
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3,
    );
    canvas.drawCircle(
      marker,
      6,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );
  }

  @override
  bool shouldRepaint(_WheelPainter oldDelegate) => oldDelegate.hsv != hsv;
}
