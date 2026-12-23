import 'package:material_ui/material_ui.dart';

/// A square checkmark with a stable hit area and no separate ink backdrop.
class NoteSelectionCheckboxFace extends StatelessWidget {
  const NoteSelectionCheckboxFace({
    super.key,
    required this.child,
    this.visualOffset = Offset.zero,
    this.outline = const Color(0xddffffff),
  });

  final Checkbox child;
  final Offset visualOffset;
  final Color outline;

  @override
  Widget build(BuildContext context) => CheckboxTheme(
    data: CheckboxTheme.of(context).copyWith(
      overlayColor: const WidgetStatePropertyAll(Colors.transparent),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
      fillColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected)
            ? Theme.of(context).colorScheme.primary
            : Theme.of(context).colorScheme.surface,
      ),
      checkColor: WidgetStatePropertyAll(
        Theme.of(context).colorScheme.onPrimary,
      ),
      side: WidgetStateBorderSide.resolveWith((states) {
        final selected = states.contains(WidgetState.selected);
        final focused = states.contains(WidgetState.focused);
        if (focused || states.contains(WidgetState.hovered)) {
          return BorderSide(
            color: selected
                ? Theme.of(context).colorScheme.onPrimary
                : const Color(0xff3b82f6),
            width: focused ? 3 : 2,
          );
        }
        return BorderSide(
          color: selected ? Colors.transparent : outline,
          width: 2,
        );
      }),
    ),
    child: SizedBox.square(
      dimension: 44,
      child: Transform.translate(
        offset: visualOffset,
        transformHitTests: false,
        child: child,
      ),
    ),
  );
}
