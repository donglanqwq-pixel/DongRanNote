import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'menu_motion.dart';

/// A retained section: parameters stay available across repeated operations.
class UtilitySection extends StatelessWidget {
  const UtilitySection({
    super.key,
    required this.icon,
    required this.label,
    required this.expanded,
    this.prebuild = false,
    required this.onPressed,
    required this.child,
  });
  final IconData icon;
  final String label;
  final bool expanded;
  final bool prebuild;
  final VoidCallback onPressed;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).shortestSide < 600;
    const duration = Duration(milliseconds: 220);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Tooltip(
            message: label,
            child: TextButton(
              onPressed: onPressed,
              style: TextButton.styleFrom(
                minimumSize: Size.fromHeight(compact ? 44 : 48),
                tapTargetSize: compact
                    ? MaterialTapTargetSize.shrinkWrap
                    : MaterialTapTargetSize.padded,
                padding: EdgeInsets.symmetric(
                  horizontal: compact ? 10 : 12,
                  vertical: compact ? 6 : 10,
                ),
              ),
              child: Row(
                children: [
                  Icon(icon, size: 20),
                  const SizedBox(width: 12),
                  Expanded(child: Text(label)),
                  AnimatedRotation(
                    turns: expanded ? .5 : 0,
                    duration: duration,
                    child: const Icon(LucideIcons.chevronDown, size: 18),
                  ),
                ],
              ),
            ),
          ),
        ),
        RetainedUtilityContent(
          expanded: expanded,
          prebuild: prebuild,
          padding: compact
              ? const EdgeInsets.fromLTRB(10, 4, 10, 8)
              : const EdgeInsets.fromLTRB(12, 4, 12, 12),
          child: child,
        ),
      ],
    );
  }
}

/// The shared retained-section transition, also used without a heading row.
class RetainedUtilityContent extends StatelessWidget {
  const RetainedUtilityContent({
    super.key,
    required this.expanded,
    this.prebuild = false,
    required this.child,
    this.padding = EdgeInsets.zero,
  });
  final bool expanded;
  final bool prebuild;
  final Widget child;
  final EdgeInsetsGeometry padding;
  @override
  Widget build(BuildContext context) => NotePresence(
    visible: expanded,
    maintainState: true,
    prebuild: prebuild,
    axis: Axis.vertical,
    alignment: Alignment.topCenter,
    child: Padding(padding: padding, child: child),
  );
}
