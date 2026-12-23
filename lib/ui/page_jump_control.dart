import 'dart:math' as math;

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import 'common.dart';
import 'note_menu.dart' show NoteGlassSurface, noteDestructiveColorFor;

/// A labeled command in the page workspace; the whole label is a touch target.
class PageWorkspaceButton extends StatelessWidget {
  const PageWorkspaceButton({
    super.key,
    required this.icon,
    required this.label,
    this.tooltip,
    this.selected,
    this.destructive = false,
    this.viewportAction = false,
    required this.onPressed,
  });

  final IconData icon;
  final String label;
  final String? tooltip;
  final bool? selected;
  final bool destructive;
  final bool viewportAction;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final foreground = NoteGlassSurface.foregroundOf(context);
    final danger = noteDestructiveColorFor(context);
    final accent = NoteGlassSurface.accentOf(context);
    final stacked =
        viewportAction && MediaQuery.sizeOf(context).shortestSide < 600;
    final largeText = MediaQuery.textScalerOf(context).scale(12) > 14;
    return Semantics(
      selected: selected,
      child: Tooltip(
        message: tooltip ?? label,
        child: TextButton(
          style: TextButton.styleFrom(
            foregroundColor: destructive
                ? danger
                : selected == true
                ? accent
                : foreground,
            disabledForegroundColor: destructive
                ? danger.withValues(alpha: .38)
                : foreground.withValues(alpha: .38),
            backgroundColor: selected == true
                ? accent.withValues(alpha: .14)
                : foreground.withValues(alpha: .06),
            visualDensity: viewportAction ? VisualDensity.standard : null,
            minimumSize: const Size(44, 44),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
            padding: EdgeInsets.symmetric(
              horizontal: viewportAction ? (stacked ? 4 : 6) : 10,
              vertical: 8,
            ),
            textStyle: Theme.of(context).textTheme.labelMedium
                ?.copyWith(fontWeight: FontWeight.w500),
          ),
          onPressed: onPressed,
          child: stacked
              ? Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  mainAxisSize: MainAxisSize.min,
                  spacing: 4,
                  children: [
                    Icon(icon, size: 16),
                    Text(label, textAlign: TextAlign.center),
                  ],
                )
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon, size: 16),
                    const SizedBox(width: 5),
                    Flexible(
                      child: viewportAction && largeText && !label.contains(' ')
                          ? ConstrainedBox(
                              constraints: BoxConstraints(
                                maxWidth:
                                    MediaQuery.textScalerOf(context).scale(12) *
                                    2.6,
                              ),
                              child: Text(label, textAlign: TextAlign.center),
                            )
                          : Text(label, textAlign: TextAlign.center),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}

class PageJumpControl extends StatefulWidget {
  const PageJumpControl({
    super.key,
    required this.page,
    required this.count,
    required this.onJump,
    this.onNextAtEnd,
  });

  final int page, count;
  final ValueChanged<int> onJump;
  final VoidCallback? onNextAtEnd;

  @override
  State<PageJumpControl> createState() => _PageJumpControlState();
}

class _PageJumpControlState extends State<PageJumpControl> {
  late final _controller = TextEditingController(text: '${widget.page}');
  final _focus = FocusNode();

  @override
  void didUpdateWidget(PageJumpControl oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.page != widget.page) _syncInput(widget.page);
  }

  void _syncInput(int page) {
    final text = '$page';
    _controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  void _jump(int page) {
    _syncInput(page);
    _focus.unfocus();
    widget.onJump(page);
  }

  void _submit(String text) {
    final page = int.tryParse(text.trim());
    if (page != null && page >= 1 && page <= widget.count) _jump(page);
  }

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).shortestSide < 600;
    final foreground = NoteGlassSurface.foregroundOf(context);
    final secondary = NoteGlassSurface.secondaryForegroundOf(context);
    final style = Theme.of(context).textTheme.bodyLarge!
        .copyWith(color: foreground, fontWeight: FontWeight.w600);
    final totalStyle = Theme.of(context).textTheme.bodyMedium!
        .copyWith(color: secondary);
    final scaler = MediaQuery.textScalerOf(context);

    double textWidth(String text, TextStyle style) {
      final painter = TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: Directionality.of(context),
        textScaler: scaler,
      )..layout();
      final width = painter.width;
      painter.dispose();
      return width;
    }

    final totalText = '/ ${widget.count}';
    final totalWidth = textWidth(totalText, totalStyle);
    Widget input(double width) => SizedBox(
      width: width,
      child: Semantics(
        label: '跳转页码',
        child: TextField(
          key: const ValueKey('page-jump-input'),
          controller: _controller,
          focusNode: _focus,
          style: style,
          textAlign: TextAlign.center,
          keyboardType: TextInputType.number,
          textInputAction: TextInputAction.go,
          decoration: InputDecoration(
            filled: true,
            fillColor: foreground.withValues(alpha: .08),
            isDense: true,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
              borderSide: BorderSide(color: foreground.withValues(alpha: .14)),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
              borderSide: BorderSide(color: foreground.withValues(alpha: .14)),
            ),
            contentPadding: EdgeInsets.symmetric(vertical: compact ? 8 : 10),
          ),
          onSubmitted: _submit,
        ),
      ),
    );
    Widget arrow(bool previous) => SizedBox.square(
      dimension: 44,
      // Loosen the visual constraints without reducing the padded hit target.
      child: Center(
        child: ToolButton(
          key: ValueKey(previous ? 'page-jump-previous' : 'page-jump-next'),
          icon: previous ? LucideIcons.arrowLeft : LucideIcons.arrowRight,
          label: previous ? '上一页' : '下一页',
          onPressed: previous
              ? (widget.page > 1 ? () => _jump(widget.page - 1) : null)
              : (widget.page < widget.count
                    ? () => _jump(widget.page + 1)
                    : widget.onNextAtEnd),
        ),
      ),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        const arrowsWidth = 88.0;
        final desiredInput = math.max(
          36.0,
          textWidth('8' * widget.count.toString().length, style) + 18,
        );
        const numberGap = 4.0;
        const minimumCountWidth = 24.0;
        final numberArea = math.max(52.0, constraints.maxWidth - arrowsWidth);
        // Keep the editable number centered as well as leaving a strip where
        // the total can be dragged without competing with text selection.
        final countWidth = math.min(
          totalWidth,
          math.max(minimumCountWidth, numberArea - desiredInput - numberGap),
        );
        final inputWidth = math.min(
          desiredInput,
          numberArea - numberGap - countWidth,
        );
        final row = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            arrow(true),
            input(inputWidth),
            const SizedBox(width: numberGap),
            SizedBox(
              width: countWidth,
              child: SingleChildScrollView(
                key: const ValueKey('page-jump-number-viewport'),
                scrollDirection: Axis.horizontal,
                primary: false,
                clipBehavior: Clip.hardEdge,
                child: Text(
                  totalText,
                  style: totalStyle,
                  maxLines: 1,
                  softWrap: false,
                ),
              ),
            ),
            arrow(false),
          ],
        );
        if (arrowsWidth + inputWidth + numberGap + countWidth <=
            constraints.maxWidth) {
          return row;
        }
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          primary: false,
          child: row,
        );
      },
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }
}
