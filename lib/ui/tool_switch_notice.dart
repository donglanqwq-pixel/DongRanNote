import 'package:material_ui/material_ui.dart';

import 'note_menu.dart';

/// One coalescing, touch-through status icon for platforms without UIKit.
class ToolSwitchNotice extends StatefulWidget {
  const ToolSwitchNotice({super.key, this.icon, this.label = ''});
  final IconData? icon;
  final String label;
  @override
  State<ToolSwitchNotice> createState() => _ToolSwitchNoticeState();
}

class _ToolSwitchNoticeState extends State<ToolSwitchNotice>
    with SingleTickerProviderStateMixin {
  late final motion = AnimationController(
    animationBehavior: AnimationBehavior.preserve,
    vsync: this,
    duration: const Duration(milliseconds: 220),
    reverseDuration: const Duration(milliseconds: 160),
    value: widget.icon == null ? 0 : 1,
  );
  IconData? icon;
  String label = '';
  @override
  void initState() {
    super.initState();
    icon = widget.icon;
    label = widget.label;
  }

  @override
  void didUpdateWidget(ToolSwitchNotice oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.icon != null) {
      icon = widget.icon;
      label = widget.label;
    }
    if (widget.icon == null) {
      motion.reverse();
    } else {
      motion.forward();
    }
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: Padding(
          padding: const EdgeInsets.only(top: 8),
          child: AnimatedBuilder(
            animation: motion,
            builder: (context, _) {
              if (motion.isDismissed) return const SizedBox.shrink();
              final progress = Curves.easeOutCubic.transform(motion.value);
              return Opacity(
                opacity: progress,
                child: Transform.translate(
                  offset: Offset(0, -80 * (1 - progress)),
                  child: Semantics(
                    liveRegion: widget.icon != null,
                    label: label,
                    child: NoteGlassSurface(
                      radius: 12,
                      child: SizedBox(
                        key: const ValueKey('tool-switch-notice'),
                        width: 60,
                        height: 52,
                        child: Center(
                          child: Builder(
                            builder: (context) => Icon(
                              icon ?? widget.icon,
                              size: 26,
                              color: NoteGlassSurface.foregroundOf(context),
                            ),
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
    ),
  );
  @override
  void dispose() {
    motion.dispose();
    super.dispose();
  }
}
