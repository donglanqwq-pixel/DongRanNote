import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'note_menu.dart';
import 'card_menu.dart';

/// A setting and its compact current-value menu share one horizontal row.
class SettingChoice<T> extends StatelessWidget {
  const SettingChoice({
    super.key,
    required this.label,
    required this.valueLabel,
    required this.itemBuilder,
    required this.onSelected,
    this.menuKey,
    this.currentValue,
    this.isChoice = true,
    this.padding = const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
  });

  final String label, valueLabel;
  final PopupMenuItemBuilder<T> itemBuilder;
  final ValueChanged<T> onSelected;
  final Key? menuKey;
  final T? currentValue;
  final bool isChoice;

  /// Outer alignment insets; rows always retain scaled vertical breathing room.
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final insets = padding.resolve(Directionality.of(context));
    final minimum = math.max(
      4.0,
      MediaQuery.textScalerOf(context).scale(16) / 4,
    );
    return Padding(
      padding: EdgeInsets.fromLTRB(
        insets.left,
        math.max(minimum, insets.top),
        insets.right,
        math.max(minimum, insets.bottom),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) => Row(
          children: [
            Expanded(
              child: Text(label, style: Theme.of(context).textTheme.bodyLarge),
            ),
            const SizedBox(width: 8),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: constraints.maxWidth * .55),
              child: TextButtonTheme(
                data: TextButtonThemeData(
                  style:
                      (Theme.of(context).textButtonTheme.style ??
                              const ButtonStyle())
                          .copyWith(
                            minimumSize: const WidgetStatePropertyAll(
                              Size(44, 44),
                            ),
                            padding: const WidgetStatePropertyAll(
                              EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                            ),
                            shape: WidgetStatePropertyAll(
                              RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                                side: BorderSide(
                                  color: NoteGlassSurface.foregroundOf(context)
                                      .withValues(alpha: .12),
                                ),
                              ),
                            ),
                            backgroundColor: WidgetStatePropertyAll(
                              NoteGlassSurface.foregroundOf(context)
                                  .withValues(alpha: .08),
                            ),
                            foregroundColor: WidgetStatePropertyAll(
                              NoteGlassSurface.foregroundOf(context),
                            ),
                          ),
                ),
                child: NoteCardMenuAnchor(
                  matchSourceEdge: true,
                  child: NoteCardMenuContent(
                    background: NoteGlassSurface.foregroundOf(context)
                        .withValues(alpha: .08),
                    child: NoteMenuButton<T>(
                      key: menuKey,
                      alignToEnd: true,
                      tooltip: label,
                      itemBuilder: itemBuilder,
                      isChoice: isChoice,
                      currentValue: currentValue,
                      onSelected: onSelected,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(valueLabel, textAlign: TextAlign.end),
                          ),
                          const SizedBox(width: 6),
                          const Icon(LucideIcons.chevronDown, size: 16),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
