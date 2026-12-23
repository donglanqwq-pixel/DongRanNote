import 'dart:math' as math;
import 'dart:ui' show SemanticsRole;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'note_menu.dart' show NoteGlassSurface;
import 'menu_motion.dart';
import 'toolbar_popover.dart';

bool useCompactNotePanels(BuildContext context) =>
    MediaQuery.sizeOf(context).shortestSide < 600;

/// Shrink the floating workspace, never the canvas or accessible text scale.
double notePanelWidth(BuildContext context, double preferred) =>
    useCompactNotePanels(context)
    ? math.min(
        (preferred * .82).roundToDouble(),
        MediaQuery.sizeOf(context).width * .86,
      )
    : preferred;

/// Content-sized parameters; the host route owns dismissal and motion.
class NoteDialog extends StatelessWidget {
  const NoteDialog({
    super.key,
    required this.title,
    this.titleTrailing,
    this.titleVisible = true,
    required this.content,
    this.actions = const [],
    this.width = 340,
    this.scrollContent = true,
  });

  final String title;
  final bool titleVisible;
  final Widget? titleTrailing;
  final Widget content;
  final List<Widget> actions;
  final double width;

  /// Bounded workspaces already own their scrollable regions.
  final bool scrollContent;

  @override
  Widget build(BuildContext context) {
    final popover = InheritedToolbarPopover.of(context);
    final compact = useCompactNotePanels(context);
    final inset = compact ? 14.0 : 20.0;
    const actionGap = 16.0;
    // On native iOS, focus already lands on the title when the dialog opens.
    final namesModal =
        !popover && (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS);
    final titleText = Text(title);
    final titleSemantics = popover
        ? titleText
        : namesModal
        ? ExcludeSemantics(child: titleText)
        : Semantics(container: true, child: titleText);
    final titleLabel = AnimatedOpacity(
      opacity: titleVisible ? 1 : 0,
      alwaysIncludeSemantics: true,
      duration: noteMenuAnimationStyle(context).duration ?? Duration.zero,
      child: titleSemantics,
    );
    final trailing = titleTrailing;
    final heading = DefaultTextStyle.merge(
      style: const TextStyle(
        fontSize: 18,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.2,
      ),
      child: trailing == null
          ? titleLabel
          : Row(
              children: [
                Expanded(child: titleLabel),
                trailing,
              ],
            ),
    );
    final headingGap = SizedBox(height: compact ? 10 : 16);
    final footer = OverflowBar(
      alignment: MainAxisAlignment.end,
      spacing: 8,
      overflowSpacing: 8,
      children: actions,
    );
    Widget stack(List<Widget> children) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
    Widget frame(
      Widget child, {
      double? verticalInset,
      bool scrollGutter = false,
    }) => SizedBox(
      width: notePanelWidth(context, width),
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          inset,
          verticalInset ?? inset,
          scrollGutter ? 0 : inset,
          verticalInset ?? inset,
        ),
        child: child,
      ),
    );
    Widget boundedActions() {
      final details = stack([heading, headingGap, content]);
      return LayoutBuilder(
        builder: (context, constraints) {
          // Keep both subtrees mounted when the toolbar moves or a keyboard
          // changes the available height. Long errors or wrapped large-text
          // actions can scroll without taking the entire body viewport.
          final verticalInset = math.min(inset, constraints.maxHeight / 8);
          final inside = constraints.maxHeight - 2 * verticalInset;
          final gap = math.min(actionGap, inside / 10);
          final bodyReserve = math.min(160.0, (inside - gap) * 2 / 3);
          return frame(
            stack([
              Flexible(
                child: SingleChildScrollView(
                  padding: EdgeInsets.only(right: inset),
                  child: details,
                ),
              ),
              SizedBox(height: gap),
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: inside - gap - bodyReserve,
                ),
                child: SingleChildScrollView(
                  primary: false,
                  padding: EdgeInsets.only(right: inset),
                  child: footer,
                ),
              ),
            ]),
            verticalInset: verticalInset,
            scrollGutter: true,
          );
        },
      );
    }

    if (popover) {
      return actions.isEmpty
          ? SingleChildScrollView(
              child: frame(stack([heading, headingGap, content])),
            )
          : boundedActions();
    }
    final body = actions.isNotEmpty
        ? boundedActions()
        : frame(
            stack([
              heading,
              headingGap,
              Flexible(
                child: scrollContent
                    ? SingleChildScrollView(child: content)
                    : content,
              ),
            ]),
          );
    final surface = NoteGlassSurface(radius: 26, child: body);
    return Dialog(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      semanticsRole: namesModal ? SemanticsRole.none : SemanticsRole.dialog,
      child: namesModal
          ? Semantics(
              role: SemanticsRole.dialog,
              scopesRoute: true,
              namesRoute: true,
              explicitChildNodes: true,
              label: title,
              child: surface,
            )
          : surface,
    );
  }
}
