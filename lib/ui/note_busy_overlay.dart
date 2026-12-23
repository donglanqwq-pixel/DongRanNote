import 'package:material_ui/material_ui.dart';

import 'menu_motion.dart';
import 'note_menu.dart' show NoteGlassSurface;

/// A single busy surface that retains its last content throughout dismissal.
/// Place in a [Positioned.fill]; the caller owns keyboard and back arbitration.
class NoteBusyOverlay extends StatefulWidget {
  const NoteBusyOverlay({
    super.key,
    required this.visible,
    this.progress,
    this.label,
  });

  final bool visible;
  final double? progress;
  final String? label;

  @override
  State<NoteBusyOverlay> createState() => _NoteBusyOverlayState();
}

class _NoteBusyOverlayState extends State<NoteBusyOverlay>
    with SingleTickerProviderStateMixin {
  late final _motion = AnimationController(
    vsync: this,
    animationBehavior: AnimationBehavior.preserve,
  );
  double? _progress;
  String? _label;

  @override
  void initState() {
    super.initState();
    _progress = widget.progress;
    _label = widget.label;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _driveMotion();
  }

  @override
  void didUpdateWidget(NoteBusyOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible) {
      _progress = widget.progress;
      _label = widget.label;
    }
    if (oldWidget.visible != widget.visible) {
      _driveMotion();
    }
  }

  void _driveMotion() {
    final style = noteMenuAnimationStyle(context);
    if (widget.visible) {
      _motion.animateTo(1, duration: style.duration, curve: style.curve!);
      return;
    }
    // An early handoff still gets a full fade, starting at the painted alpha.
    // reverse() would scale the duration to just the elapsed entrance fraction.
    _motion.animateBack(
      0,
      duration: style.reverseDuration,
      curve: style.reverseCurve!,
    );
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    ignoring: !widget.visible,
    child: ExcludeFocus(
      excluding: !widget.visible,
      child: ExcludeSemantics(
        excluding: !widget.visible,
        child: AnimatedBuilder(
          animation: _motion,
          builder: (context, _) {
            if (_motion.isDismissed) return const SizedBox.shrink();
            return Opacity(
              opacity: _motion.value,
              child: ColoredBox(
                color: const Color(0x44000000),
                child: SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Center(
                      child: NoteGlassSurface(
                        radius: 26,
                        child: Builder(
                          builder: (context) {
                            final foreground = NoteGlassSurface.foregroundOf(
                              context,
                            );
                            return SingleChildScrollView(
                              padding: const EdgeInsets.all(24),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  CircularProgressIndicator(
                                    value: _progress,
                                    color: foreground,
                                  ),
                                  if (_label != null) ...[
                                    const SizedBox(height: 16),
                                    Text(
                                      _label!,
                                      textAlign: TextAlign.center,
                                      style: TextStyle(color: foreground),
                                    ),
                                  ],
                                ],
                              ),
                            );
                          },
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    ),
  );

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }
}
