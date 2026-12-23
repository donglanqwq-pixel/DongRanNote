import 'dart:async';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import 'note_menu.dart' show NoteGlassSurface;
import 'toolbar_hold.dart';

import 'toolbar_metrics.dart';

/// Selection follows the actual activating pointer, not the last pointer seen
/// elsewhere on the canvas. Keyboard/accessibility activation defaults to pen.
class InputToolButton extends StatefulWidget {
  const InputToolButton({
    super.key,
    required this.icon,
    required this.label,
    required this.fingerSelected,
    required this.pencilSelected,
    required this.onSelected,
    required this.onLongPress,
    this.propertiesActive = false,
  });
  final IconData icon;
  final String label;
  final bool fingerSelected, pencilSelected;
  final bool propertiesActive;
  final ValueChanged<ui.PointerDeviceKind> onSelected;
  final VoidCallback onLongPress;
  @override
  State<InputToolButton> createState() => _InputToolButtonState();
}

class _InputToolButtonState extends State<InputToolButton> {
  bool _pressed = false;
  ui.PointerDeviceKind? _kind;
  int _generation = 0;
  final _pointers = <int>{};
  bool _multiple = false;
  void _clear() {
    _kind = null;
    _generation++;
    if (_pointers.isEmpty) _multiple = false;
  }

  @override
  Widget build(BuildContext context) {
    final foreground = NoteGlassSurface.foregroundOf(context);
    final accent = NoteGlassSurface.accentOf(context);
    final selectedFill = NoteGlassSurface.accentForegroundOf(context);
    final selectedForeground = selectedFill.computeLuminance() > .179
        ? const Color(0xff171b23)
        : Colors.white;
    final primarySelected = widget.propertiesActive || widget.pencilSelected;
    final secondaryTouchOnly =
        widget.fingerSelected &&
        !widget.pencilSelected &&
        !widget.propertiesActive;
    return Listener(
      onPointerDown: (event) {
        setState(() => _pressed = true);
        _pointers.add(event.pointer);
        if (_pointers.length == 1) {
          _kind = event.kind;
        } else {
          _multiple = true;
        }
        _generation++;
      },
      onPointerCancel: (event) {
        setState(() => _pressed = false);
        _pointers.remove(event.pointer);
        if (_pointers.isEmpty) _clear();
      },
      onPointerUp: (event) {
        setState(() => _pressed = false);
        _pointers.remove(event.pointer);
        final generation = _generation;
        scheduleMicrotask(() {
          if (_generation == generation && _pointers.isEmpty) _clear();
        });
      },
      child: Semantics(
        value: [
          if (widget.fingerSelected) '手指已选',
          if (widget.pencilSelected) '笔已选',
        ].join('，'),
        child: AnimatedScale(
          scale: _pressed && !widget.propertiesActive ? .88 : 1,
          duration: widget.propertiesActive
              ? Duration.zero
              : const Duration(milliseconds: 100),
          child: TooltipVisibility(
            visible: !widget.propertiesActive,
            child: ToolbarHold(
              onMenu: () {
                if (_multiple) return;
                _clear();
                widget.onLongPress();
              },
              child: IconButton(
                tooltip: widget.label,
                style: ButtonStyle(
                  foregroundColor: WidgetStatePropertyAll(
                    primarySelected ? selectedForeground : foreground,
                  ),
                  minimumSize: const WidgetStatePropertyAll(
                    Size.square(toolbarHighlightDiameter),
                  ),
                  maximumSize: const WidgetStatePropertyAll(
                    Size.square(toolbarHighlightDiameter),
                  ),
                  tapTargetSize: MaterialTapTargetSize.padded,
                  padding: const WidgetStatePropertyAll(EdgeInsets.zero),
                  backgroundColor: WidgetStatePropertyAll(
                    primarySelected
                        ? selectedFill
                        : secondaryTouchOnly
                        ? foreground.withValues(alpha: .06)
                        : Colors.transparent,
                  ),
                  side: WidgetStatePropertyAll(
                    widget.pencilSelected && !widget.propertiesActive
                        ? BorderSide(
                            color: accent.withValues(alpha: .48),
                            width: 1.35,
                          )
                        : BorderSide.none,
                  ),
                  overlayColor: WidgetStatePropertyAll(
                    foreground.withValues(alpha: .10),
                  ),
                  shape: const WidgetStatePropertyAll(CircleBorder()),
                ),
                icon: Icon(widget.icon, size: 20),
                onPressed: () {
                  if (_multiple) return;
                  final kind = _kind ?? ui.PointerDeviceKind.mouse;
                  _clear();
                  widget.onSelected(kind);
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}
