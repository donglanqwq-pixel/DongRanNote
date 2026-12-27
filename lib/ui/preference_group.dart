import 'package:material_ui/material_ui.dart';

import 'note_menu.dart' show NoteGlassSurface;

class PreferenceHeading extends StatelessWidget {
  const PreferenceHeading(this.title, {super.key});

  final String title;

  @override
  Widget build(BuildContext context) {
    final secondary = NoteGlassSurface.secondaryForegroundOf(context);
    final accent = NoteGlassSurface.accentOf(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
      child: Row(
        children: [
          Container(
            width: 3,
            height: 14,
            margin: const EdgeInsets.only(right: 8),
            decoration: BoxDecoration(
              color: accent,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Expanded(
            child: Text(
              title,
              style: Theme.of(context).textTheme.labelLarge?.copyWith(
                fontWeight: FontWeight.w600,
                letterSpacing: 0.4,
                color: secondary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class PreferenceGroup extends StatelessWidget {
  const PreferenceGroup({super.key, required this.children});

  final List<Widget> children;

  static Color? surfaceColor(BuildContext context) {
    final foreground = NoteGlassSurface.foregroundOf(context);
    final accent = NoteGlassSurface.accentOf(context);
    final darkSurface = foreground.computeLuminance() > .5;
    return Color.lerp(
      foreground.withValues(alpha: darkSurface ? .06 : .04),
      accent.withValues(alpha: darkSurface ? .09 : .05),
      .35,
    );
  }

  @override
  Widget build(BuildContext context) {
    final foreground = NoteGlassSurface.foregroundOf(context);
    final accent = NoteGlassSurface.accentOf(context);
    // All dimensions are fixed for this group. Keep Divider's same border
    // and theme radius without its Center/Container layout wrappers.
    final divider = SizedBox(
      width: double.infinity,
      height: 9,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4.125),
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: DividerTheme.of(context).radius,
            border: Border(
              bottom: BorderSide(
                color: foreground.withValues(alpha: .08),
                width: 0.75,
              ),
            ),
          ),
        ),
      ),
    );
    final rows = Column(
      children: [
        for (var i = 0; i < children.length; i++) ...[
          children[i],
          if (i < children.length - 1) divider,
        ],
      ],
    );
    return Material(
      color: surfaceColor(context),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: Color.lerp(
            foreground.withValues(alpha: .08),
            accent.withValues(alpha: .20),
            .35,
          )!,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: rows,
    );
  }
}
