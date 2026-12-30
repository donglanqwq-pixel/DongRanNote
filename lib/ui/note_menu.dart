import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'app_theme.dart' show NoteAccentTheme;
import 'toolbar_popover.dart';
import 'toolbar_hold.dart';
import 'toolbar_metrics.dart';
import 'card_menu.dart';
import 'menu_motion.dart';

const noteCommandMenuMinWidth = 172.0;
const noteDestructiveColor = Color(0xffff8a90);
const noteDestructiveLightColor = Color(0xff3d0010);
const noteDestructiveTextStyle = TextStyle(color: noteDestructiveColor);

Color noteDestructiveColorFor(BuildContext context) =>
    NoteGlassSurface.foregroundOf(context).computeLuminance() < 0.3
    ? noteDestructiveLightColor
    : noteDestructiveColor;

TextStyle noteDestructiveTextStyleFor(BuildContext context) =>
    TextStyle(color: noteDestructiveColorFor(context));

/// Keep the destructive style on both the command and its icon row.
extension NoteCommandItems on BuildContext {
  PopupMenuItem<String> menuAction(
    String value,
    IconData icon,
    String label, {
    bool destructive = false,
  }) => PopupMenuItem(
    value: value,
    textStyle: destructive ? noteDestructiveTextStyle : null,
    child: noteMenuRow(this, icon, label, destructive: destructive),
  );
}

Widget noteMenuRow(
  BuildContext context,
  IconData icon,
  String label, {
  Matrix4? iconTransform,
  bool destructive = false,
}) {
  final color = destructive
      ? noteDestructiveColorFor(context)
      : NoteGlassSurface.foregroundOf(context);
  return Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (iconTransform == null)
        Icon(icon, size: 17, color: color)
      else
        Transform(
          alignment: Alignment.center,
          transform: iconTransform,
          child: Icon(icon, size: 17, color: color),
        ),
      const SizedBox(width: 10),
      Flexible(
        child: Text(
          label,
          overflow: TextOverflow.ellipsis,
          style: destructive ? TextStyle(color: color) : null,
        ),
      ),
    ],
  );
}

/// Known paper colour beneath editor glass; follows captured overlay themes.
class NoteGlassBackdrop extends InheritedTheme {
  const NoteGlassBackdrop({
    super.key,
    required this.color,
    this.foreground,
    required super.child,
  });
  final Color color;
  final Color? foreground;
  static Color? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<NoteGlassBackdrop>()?.color;
  @override
  bool updateShouldNotify(NoteGlassBackdrop oldWidget) =>
      color != oldWidget.color || foreground != oldWidget.foreground;
  @override
  Widget wrap(BuildContext context, Widget child) =>
      NoteGlassBackdrop(color: color, foreground: foreground, child: child);
}

ButtonStyle noteDestructiveButtonStyleFor(BuildContext context) {
  final color = noteDestructiveColorFor(context);
  return ButtonStyle(
    foregroundColor: WidgetStateProperty.resolveWith(
      (states) => color.withValues(
        alpha: states.contains(WidgetState.disabled) ? .38 : 1,
      ),
    ),
  );
}

Widget noteCommandMenuEntries<T>({
  required List<PopupMenuEntry<T>> entries,
  required ValueChanged<int> onSelected,
  double minimumSingleItemHeight = 0,
  bool compactReadOnly = false,
  bool isChoice = false,
  T? currentValue,
}) => _NoteMenuEntries<T>(
  entries: entries,
  onSelected: onSelected,
  minimumSingleItemHeight: minimumSingleItemHeight,
  compactReadOnly: compactReadOnly,
  isChoice: isChoice,
  currentValue: currentValue,
);

/// Identify actual command rows without treating short property panels as menus.
bool noteMenuHasSingleEntry(RenderObject root) {
  final menus = <_CommandMenuBox>[];
  void visit(RenderObject object) {
    if (object is _CommandMenuBox) {
      menus.add(object);
    } else {
      object.visitChildren(visit);
    }
  }

  visit(root);
  return menus.length == 1 && menus.single.singleEntry;
}

class _CommandMenuGeometry extends SingleChildRenderObjectWidget {
  const _CommandMenuGeometry({required this.singleEntry, required super.child});
  final bool singleEntry;
  @override
  RenderObject createRenderObject(BuildContext context) =>
      _CommandMenuBox(singleEntry);
  @override
  void updateRenderObject(BuildContext context, _CommandMenuBox renderObject) {
    renderObject.singleEntry = singleEntry;
  }
}

class _CommandMenuBox extends RenderProxyBox {
  _CommandMenuBox(this.singleEntry);
  bool singleEntry;
}

/// Resolve the selection against the entries actually shown, even if the
/// source rebuilt while the menu was open.
PopupMenuItem<T>? selectedMenuItem<T>(
  List<PopupMenuEntry<T>> entries,
  int? index,
) {
  if (index == null || index < 0 || index >= entries.length) return null;
  final entry = entries[index];
  return entry is PopupMenuItem<T> && entry.enabled ? entry : null;
}

Future<T?> showNoteCommandMenu<T>({
  required BuildContext context,
  required Rect anchor,
  required List<PopupMenuEntry<T>> entries,
  required String label,
  bool alignToEnd = false,
  bool anchorIsRegion = false,
  NoteCardMenuAnchorState? card,
}) async {
  final item = await _pickCommand(
    context: context,
    entries: entries,
    label: label,
    anchor: anchor,
    alignToEnd: alignToEnd,
    anchorIsRegion: anchorIsRegion,
    card: card,
  );
  item?.onTap?.call();
  return item?.value;
}

Future<PopupMenuItem<T>?> _pickCommand<T>({
  required BuildContext context,
  required Rect anchor,
  required List<PopupMenuEntry<T>> entries,
  required String? label,
  bool alignToEnd = false,
  bool anchorIsRegion = false,
  NoteCardMenuAnchorState? card,
  Rect? toolbar,
  Axis axis = Axis.horizontal,
  bool isChoice = false,
  T? currentValue,
}) async {
  final origin = ModalRoute.of(context);
  if (entries.isEmpty || (origin != null && !origin.isCurrent)) return null;
  final index = card != null
      ? await card.openMenu<T>(
          entries: entries,
          label: label ?? '操作',
          isChoice: isChoice,
          currentValue: currentValue,
        )
      : await showToolbarCommand<int>(
          context: context,
          anchor: anchor,
          toolbar: toolbar,
          axis: axis,
          alignToEnd: alignToEnd,
          anchorIsRegion: anchorIsRegion,
          semanticLabel: label,
          builder: (context, select) => ConstrainedBox(
            constraints: const BoxConstraints(
              minWidth: noteCommandMenuMinWidth,
              maxWidth: 320,
            ),
            child: _NoteMenuEntries<T>(
              entries: entries,
              onSelected: select,
              isChoice: isChoice,
              currentValue: currentValue,
            ),
          ),
        );
  if (!context.mounted || (card != null && origin?.isCurrent == false)) {
    return null;
  }
  return selectedMenuItem(entries, index);
}

/// The same anchored glass command menu on every platform.
class NoteMenuButton<T> extends StatefulWidget {
  const NoteMenuButton({
    super.key,
    required this.itemBuilder,
    this.onSelected,
    this.onLongPress,
    this.tooltip,
    this.icon,
    this.child,
    this.alignToEnd = false,
    this.connected = false,
    this.axis = Axis.horizontal,
    this.toolbarBounds,
    this.isChoice = false,
    this.currentValue,
  });
  final PopupMenuItemBuilder<T> itemBuilder;

  /// Single-value selectors opt in; ordinary command menus remain unbounded.
  final bool isChoice;
  final T? currentValue;
  final ValueChanged<T>? onSelected;
  final VoidCallback? onLongPress;
  final String? tooltip;
  final Widget? icon, child;

  /// Align the menu's trailing edge with a row's disclosure control.
  final bool alignToEnd;
  final bool connected;
  final Axis axis;
  final Rect? Function()? toolbarBounds;
  @override
  State<NoteMenuButton<T>> createState() => _NoteMenuButtonState<T>();
}

class _NoteMenuButtonState<T> extends State<NoteMenuButton<T>> {
  bool _opening = false;
  final _ownCard = GlobalKey<NoteCardMenuAnchorState>();
  Future<void> _open() async {
    final card = NoteCardMenuAnchor.maybeOf(context) ?? _ownCard.currentState;
    if (_opening && card != null) {
      card.dismiss();
      return;
    }
    if (_opening) {
      final host = ToolbarPopoverHost.maybeOf(context);
      final box = context.findRenderObject();
      if (host == null || box is! RenderBox) return;
      final anchor = MatrixUtils.transformRect(
        box.getTransformTo(null),
        Offset.zero & box.size,
      );
      final source = host.resolveAnchor(anchor);
      if (source == null) return;
      if (host.activeAnchor == source) {
        host.dismiss();
        return;
      }
      // This source's old content may still be fading out. It must be able
      // to replace the newer source immediately during a rapid reversal.
    }
    final origin = ModalRoute.of(context);
    if (origin != null && !origin.isCurrent) return;
    final entries = widget.itemBuilder(context);
    if (entries.isEmpty) return;
    if (card == null) HapticFeedback.selectionClick();
    _opening = true;
    try {
      final box = context.findRenderObject()! as RenderBox;
      final anchor = MatrixUtils.transformRect(
        box.getTransformTo(null),
        Offset.zero & box.size,
      );
      final item = await _pickCommand<T>(
        context: context,
        entries: entries,
        anchor: anchor,
        label: widget.tooltip,
        card: card,
        toolbar: card == null ? widget.toolbarBounds?.call() : null,
        axis: widget.axis,
        alignToEnd: widget.alignToEnd,
        isChoice: widget.isChoice,
        currentValue: widget.currentValue,
      );
      if (item != null && item.value != null && mounted) {
        item.onTap?.call();
        widget.onSelected?.call(item.value as T);
      }
    } finally {
      _opening = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final ownCard =
        !widget.connected && NoteCardMenuAnchor.maybeOf(context) == null;
    final host = widget.connected ? ToolbarPopoverHost.maybeOf(context) : null;
    final active =
        host?.activeAnchor != null && host!.activeAnchor == widget.key;
    final button = widget.child == null
        ? IconButton(
            tooltip: widget.tooltip,
            style: !widget.connected
                ? null
                : IconButton.styleFrom(
                    foregroundColor: active
                        ? NoteGlassSurface.accentOf(context)
                        : null,
                    backgroundColor: active
                        ? NoteGlassSurface.accentOf(context)
                              .withValues(alpha: .16)
                        : Colors.transparent,
                    minimumSize: const Size.square(32),
                    maximumSize: const Size.square(32),
                    padding: const EdgeInsets.all(6),
                    tapTargetSize: MaterialTapTargetSize.padded,
                    shape: const CircleBorder(),
                  ),
            icon: widget.icon ?? const Icon(LucideIcons.ellipsis),
            onPressed: _open,
            onLongPress: widget.connected ? null : widget.onLongPress,
          )
        : Tooltip(
            message: widget.tooltip ?? '',
            child: TextButton(onPressed: _open, child: widget.child!),
          );
    if (ownCard) {
      return NoteCardMenuAnchor(
        key: _ownCard,
        matchSourceEdge: true,
        child: NoteCardMenuContent(
          background: Colors.transparent,
          child: button,
        ),
      );
    }
    if (!widget.connected) return button;
    return ToolbarHold(onMenu: _open, child: button);
  }
}

/// All command sources paint the same rows inside the connected surface.
class _NoteMenuEntries<T> extends StatefulWidget {
  const _NoteMenuEntries({
    required this.entries,
    required this.onSelected,
    this.minimumSingleItemHeight = 0,
    this.compactReadOnly = false,
    this.isChoice = false,
    this.currentValue,
  });
  final bool isChoice;
  final T? currentValue;
  final List<PopupMenuEntry<T>> entries;
  final ValueChanged<int> onSelected;
  final double minimumSingleItemHeight;
  final bool compactReadOnly;

  @override
  State<_NoteMenuEntries<T>> createState() => _NoteMenuEntriesState<T>();
}

class _NoteMenuEntriesState<T> extends State<_NoteMenuEntries<T>> {
  final _commandFocus = <int, FocusNode>{};
  final _menuFocus = FocusNode(
    debugLabel: 'Menu commands',
    skipTraversal: true,
  );
  final _focusAncestors = <FocusNode>[];
  final _scroll = ScrollController(keepScrollOffset: false);
  final _currentRow = GlobalKey();
  bool _currentRevealed = false;
  bool _initialFocusClaimed = false;
  bool _focusScheduled = false;
  bool selected = false;
  int? _activeIndex;

  FocusNode _focusFor(int index) => _commandFocus.putIfAbsent(
    index,
    () => FocusNode(debugLabel: 'Menu command $index'),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    for (final node in _focusAncestors) {
      node.removeListener(_scheduleInitialFocus);
    }
    final parent = Focus.maybeOf(context, scopeOk: true);
    _focusAncestors
      ..clear()
      ..addAll([?parent, ...?parent?.ancestors]);
    for (final node in _focusAncestors) {
      node.addListener(_scheduleInitialFocus);
    }
    _scheduleInitialFocus();
    if (widget.isChoice && !_currentRevealed) {
      _currentRevealed = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final row = _currentRow.currentContext;
        if (row != null) Scrollable.ensureVisible(row, alignment: .5);
      });
    }
  }

  void _scheduleInitialFocus() {
    if (_initialFocusClaimed || _focusScheduled || selected) return;
    _focusScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _focusScheduled = false;
      if (!mounted || selected) return;
      // Entry belongs to the container until a pointer or keyboard action
      // chooses a row, including menus hosted inside the toolbar.
      final focus = _activeIndex != null
          ? _focusFor(_activeIndex!)
          : _menuFocus;
      if (focus.context == null ||
          !focus.canRequestFocus ||
          ModalRoute.isCurrentOf(context) == false) {
        return;
      }
      _initialFocusClaimed = true;
      focus.requestFocus();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void dispose() {
    for (final node in _focusAncestors) {
      node.removeListener(_scheduleInitialFocus);
    }
    for (final focus in _commandFocus.values) {
      focus.dispose();
    }
    _menuFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _activate(int index, {bool followPointer = false}) {
    if (selected) return;
    if (_activeIndex != index) setState(() => _activeIndex = index);
    final focus = _focusFor(index);
    if (followPointer && focus.canRequestFocus && !focus.hasFocus) {
      focus.requestFocus();
    }
  }

  KeyEventResult _navigateChoice(FocusNode node, KeyEvent event) {
    if (!widget.isChoice ||
        selected ||
        (event is! KeyDownEvent && event is! KeyRepeatEvent)) {
      return KeyEventResult.ignored;
    }
    final direction = event.logicalKey == LogicalKeyboardKey.arrowDown
        ? 1
        : event.logicalKey == LogicalKeyboardKey.arrowUp
        ? -1
        : 0;
    if (direction == 0) return KeyEventResult.ignored;
    final enabled = <int>[
      for (var i = 0; i < widget.entries.length; i++)
        if (widget.entries[i] is PopupMenuItem<T> &&
            (widget.entries[i] as PopupMenuItem<T>).enabled)
          i,
    ];
    if (enabled.isEmpty) return KeyEventResult.handled;
    final current = enabled.indexOf(_activeIndex ?? -1);
    final next = current < 0
        ? (direction > 0 ? enabled.first : enabled.last)
        : enabled[(current + direction) % enabled.length];
    _activate(next);
    final focus = _focusFor(next);
    focus.requestFocus();
    final row = focus.context;
    if (row != null) {
      Scrollable.ensureVisible(row, alignment: .5);
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final activeIndex = _activeIndex;
    final grouped = widget.entries.any((entry) => entry is PopupMenuDivider);
    final baseForeground = NoteGlassSurface.foregroundOf(context);
    final focusTint = baseForeground.withValues(alpha: .09);
    final divider = BorderSide(
      color: baseForeground.withValues(alpha: .08),
      width: 1,
    );
    final singleEntry =
        widget.entries.whereType<PopupMenuItem<T>>().length == 1;
    final compactValue = singleEntry && widget.minimumSingleItemHeight > 0;
    var choiceRowHeight = 46.0;
    if (widget.isChoice) {
      final choiceStyle = Theme.of(context).textTheme.bodyMedium
          ?.copyWith(fontWeight: FontWeight.w500);
      final line = TextPainter(
        text: TextSpan(text: '选项', style: choiceStyle),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout();
      choiceRowHeight = math.max(46.0, line.height + 22);
      line.dispose();
    }
    return _CommandMenuGeometry(
      singleEntry: singleEntry,
      child: Shortcuts(
        shortcuts: const {
          SingleActivator(LogicalKeyboardKey.arrowDown): NextFocusIntent(),
          SingleActivator(LogicalKeyboardKey.arrowUp): PreviousFocusIntent(),
        },
        child: IntrinsicWidth(
          key: const ValueKey('note-command-menu-entries'),
          child: FocusTraversalGroup(
            child: Focus(
              focusNode: _menuFocus,
              onKeyEvent: widget.isChoice ? _navigateChoice : null,
              includeSemantics: false,
              child: ConstrainedBox(
                constraints: widget.isChoice && !singleEntry
                    ? BoxConstraints(maxHeight: choiceRowHeight * 5 + 16)
                    : const BoxConstraints(),
                child: SingleChildScrollView(
                  controller: widget.isChoice ? _scroll : null,
                  primary: widget.isChoice ? false : null,
                  padding: widget.isChoice && !singleEntry
                      ? const EdgeInsets.symmetric(vertical: 8)
                      : EdgeInsets.zero,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = 0; i < widget.entries.length; i++)
                        if (widget.entries[i] is PopupMenuItem<T>)
                          Builder(
                            builder: (context) {
                              final item =
                                  widget.entries[i] as PopupMenuItem<T>;
                              final compactReadOnly =
                                  widget.compactReadOnly && !item.enabled;
                              final centered = item.child is Text;
                              // One visual owner for default, pointer and keyboard
                              // focus; independent InkWell overlays would leave the
                              // default row lit while the pointer highlights another.
                              final active = i == activeIndex && item.enabled;
                              final isDefaultDestructive =
                                  item.textStyle?.color == noteDestructiveColor;
                              final foreground = isDefaultDestructive
                                  ? noteDestructiveColorFor(context)
                                  : item.textStyle?.color ?? baseForeground;
                              final rowForeground = item.enabled
                                  ? foreground
                                  : foreground.withValues(alpha: .38);
                              Widget button = TextButton(
                                focusNode: _focusFor(i),
                                onHover: (hovered) {
                                  if (hovered && item.enabled) {
                                    _activate(i, followPointer: true);
                                  } else if (!hovered && _activeIndex == i) {
                                    setState(() => _activeIndex = null);
                                  }
                                },
                                onFocusChange: (focused) {
                                  if (focused && item.enabled) {
                                    _activate(i);
                                  }
                                },
                                style:
                                    TextButton.styleFrom(
                                      minimumSize: Size(
                                        48,
                                        compactReadOnly
                                            ? 0
                                            : compactValue
                                            ? math.max(
                                                44,
                                                widget.minimumSingleItemHeight,
                                              )
                                            : widget.isChoice
                                            ? choiceRowHeight
                                            : 46,
                                      ),
                                      padding: EdgeInsets.symmetric(
                                        horizontal:
                                            compactValue && !compactReadOnly
                                            ? 6
                                            : widget.isChoice
                                            ? 24
                                            : 16,
                                        vertical:
                                            compactReadOnly || compactValue
                                            ? 4
                                            : 11,
                                      ),
                                      alignment: centered
                                          ? Alignment.center
                                          : AlignmentDirectional.centerStart,
                                      disabledForegroundColor: foreground
                                          .withValues(alpha: .38),
                                      foregroundColor: foreground,
                                      backgroundColor: active
                                          ? focusTint
                                          : Colors.transparent,
                                      textStyle: Theme.of(context)
                                          .textTheme
                                          .bodyMedium
                                          ?.copyWith(
                                            fontWeight: FontWeight.w500,
                                          )
                                          .merge(item.textStyle),
                                      shape: const RoundedRectangleBorder(
                                        borderRadius: BorderRadius.zero,
                                      ),
                                      tapTargetSize:
                                          MaterialTapTargetSize.shrinkWrap,
                                      visualDensity: VisualDensity.standard,
                                    ).copyWith(
                                      // Row changes are immediate; the shared glass
                                      // surface still owns the full menu fade.
                                      animationDuration: Duration.zero,
                                      overlayColor:
                                          WidgetStateProperty.resolveWith((
                                            states,
                                          ) {
                                            if (states.contains(
                                              WidgetState.pressed,
                                            )) {
                                              return focusTint;
                                            }
                                            return Colors.transparent;
                                          }),
                                    ),
                                onPressed: !item.enabled
                                    ? null
                                    : () {
                                        if (!mounted || selected) return;
                                        final route = ModalRoute.of(context);
                                        if ((route != null &&
                                                !route.isCurrent) ||
                                            (route is PopupRoute &&
                                                route.animation?.status !=
                                                    AnimationStatus
                                                        .completed)) {
                                          return;
                                        }
                                        selected = true;
                                        HapticFeedback.selectionClick();
                                        widget.onSelected(i);
                                      },
                                child: ListTileTheme.merge(
                                  textColor: rowForeground,
                                  iconColor: rowForeground,
                                  minTileHeight: compactValue ? 0 : null,
                                  minVerticalPadding: compactValue ? 0 : null,
                                  minLeadingWidth: compactValue ? 20 : null,
                                  horizontalTitleGap: compactValue ? 8 : null,
                                  child: DefaultTextStyle.merge(
                                    textAlign: centered
                                        ? TextAlign.center
                                        : TextAlign.start,
                                    child: compactValue
                                        ? MediaQuery.removePadding(
                                            context: context,
                                            removeLeft: true,
                                            removeRight: true,
                                            child: IconTheme.merge(
                                              data: const IconThemeData(
                                                size: 20,
                                              ),
                                              child:
                                                  item.child ??
                                                  const SizedBox(),
                                            ),
                                          )
                                        : item.child ?? const SizedBox(),
                                  ),
                                ),
                              );
                              button = Semantics(
                                key:
                                    widget.isChoice &&
                                        item.value == widget.currentValue
                                    ? _currentRow
                                    : null,
                                selected: widget.isChoice
                                    ? item.value == widget.currentValue
                                    : null,
                                child: button,
                              );
                              button = Listener(
                                onPointerHover: item.enabled
                                    ? (_) => _activate(i, followPointer: true)
                                    : null,
                                onPointerDown: item.enabled
                                    ? (_) => _activate(i, followPointer: true)
                                    : null,
                                child: button,
                              );
                              // Overlay the separator on the row instead of reserving
                              // an unhighlighted strip between adjacent ink surfaces.
                              if (i + 1 == widget.entries.length ||
                                  (grouped
                                      ? widget.entries[i + 1]
                                            is! PopupMenuDivider
                                      : widget.entries[i + 1]
                                            is! PopupMenuItem<T>)) {
                                return button;
                              }
                              return Stack(
                                fit: StackFit.passthrough,
                                children: [
                                  button,
                                  Positioned(
                                    left: 0,
                                    right: 0,
                                    bottom: 0,
                                    child: IgnorePointer(
                                      child: FractionallySizedBox(
                                        widthFactor: .85,
                                        alignment: Alignment.center,
                                        child: DecoratedBox(
                                          decoration: BoxDecoration(
                                            border: Border(bottom: divider),
                                          ),
                                          child: SizedBox(
                                            height: divider.width,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              );
                            },
                          )
                        else if (widget.entries[i] is! PopupMenuDivider)
                          const SizedBox(height: 4),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Shared backdrop material. Blur and tone mapping stay inside the visible clip.
class NoteGlassSurface extends StatelessWidget {
  const NoteGlassSurface({
    super.key,
    required this.child,
    this.radius = 24,
    this.borderRadius,
    this.borderColor,
    this.materialColor,
    this.paintBackground = true,
    this.backgroundBlurSigma = blurSigma,
    double? reveal,
  }) : reveal = reveal ?? 1,
       _inheritsMotion = reveal == null;
  final Widget child;
  final double radius;
  final BorderRadius? borderRadius;
  final Color? borderColor;
  final Color? materialColor;

  /// Connected toolbar panels receive their glass from a single shared layer.
  final bool paintBackground;

  /// The library has already blurred its wallpaper; it only needs tone mapping.
  final double backgroundBlurSigma;

  /// Explicit progress controls blur and opacity, including both endpoints.
  /// When omitted, blur follows the surrounding presence or popup animation.
  final double reveal;
  final bool _inheritsMotion;
  static const blurSigma = 30.0;
  static final _blur = _smoothBlur(blurSigma);

  // Large GPU blurs can reconstruct a coarse downsampled texture. Finish at
  // small radius before tone mapping, keeping the total Gaussian variance.
  static ui.ImageFilter _smoothBlur(double sigma) {
    ui.ImageFilter pass(double s) => ui.ImageFilter.blur(sigmaX: s, sigmaY: s);
    if (sigma <= 12) return pass(sigma);
    final finish = ((sigma - 12) / 4).clamp(0.0, 4.0);
    return ui.ImageFilter.compose(
      outer: pass(finish),
      inner: pass(math.sqrt(sigma * sigma - finish * finish)),
    );
  }

  static ui.ImageFilter blurFor(double progress) {
    final t = progress.clamp(0.0, 1.0);
    return t == 1 ? _blur : _smoothBlur(blurSigma * t);
  }

  static const _toneCompression = .76;

  /// Keep dark and light materials in separate, readable luminance bands.
  /// The actual backdrop determines how much each pixel is lifted or lowered.
  static ui.ImageFilter filterFor(
    double progress, {
    double sigma = blurSigma,
    Brightness brightness = Brightness.dark,
  }) {
    final t = progress.clamp(0.0, 1.0);
    if (t == 1 && sigma == blurSigma) {
      return brightness == Brightness.dark
          ? _darkGlassFilter
          : _lightGlassFilter;
    }
    final tone = _toneFilter(t, brightness);
    // Keep the same composed backdrop pipeline for an already blurred wallpaper.
    return ui.ImageFilter.compose(
      outer: tone,
      inner: sigma == blurSigma ? blurFor(t) : _smoothBlur(sigma * t),
    );
  }

  static final _darkGlassFilter = ui.ImageFilter.compose(
    outer: _toneFilter(1, Brightness.dark),
    inner: _blur,
  );
  static final _lightGlassFilter = ui.ImageFilter.compose(
    outer: _toneFilter(1, Brightness.light),
    inner: _blur,
  );

  static double _midtone(Brightness brightness) =>
      brightness == Brightness.dark ? .18 : .84;

  static ColorFilter _toneFilter(double progress, Brightness brightness) {
    final strength = _toneCompression * progress;
    final gain = 1 - strength;
    final offset = strength * _midtone(brightness) * 255;
    // A neutral, positive RGB transform cannot clip a colour channel or add a
    // warm/cool cast. The luminance change is s * (target - source luminance).
    return ColorFilter.matrix([
      gain,
      0,
      0,
      0,
      offset,
      0,
      gain,
      0,
      0,
      offset,
      0,
      0,
      gain,
      0,
      offset,
      0,
      0,
      0,
      1,
      0,
    ]);
  }

  /// Equivalent to the GPU matrix for resolving foregrounds on known paper.
  static Color toneMappedColor(
    Color color, {
    double progress = 1,
    Brightness brightness = Brightness.dark,
  }) {
    final t = progress.clamp(0.0, 1.0);
    final strength = _toneCompression * t;
    final gain = 1 - strength;
    final offset = strength * _midtone(brightness);
    return Color.from(
      alpha: color.a,
      red: gain * color.r + offset,
      green: gain * color.g + offset,
      blue: gain * color.b + offset,
    );
  }

  static Color backgroundOf(BuildContext context) {
    return Colors.transparent;
  }

  static Color foregroundOf(BuildContext context) {
    final scope = context
        .dependOnInheritedWidgetOfExactType<NoteGlassBackdrop>();
    return scope?.foreground ?? nextForegroundOf(context);
  }

  static Color secondaryForegroundOf(BuildContext context) =>
      foregroundOf(context).withValues(alpha: .95);

  static Color accentOf(BuildContext context) =>
      Theme.of(context).extension<NoteAccentTheme>()?.accent ??
      const Color(0xff3b82f6);

  /// Accent ink needs stronger contrast than decorative outlines and fills.
  static Color accentForegroundOf(BuildContext context) {
    final scope = context
        .dependOnInheritedWidgetOfExactType<NoteGlassBackdrop>();
    final background = scope?.foreground != null
        ? scope!.color
        : _compositeOf(context, backgroundOf(context));
    final foreground = foregroundOf(context);
    final accent = accentOf(context);
    for (var step = 0; step <= 16; step++) {
      final candidate = Color.lerp(accent, foreground, step / 16)!;
      final a = candidate.computeLuminance();
      final b = background.computeLuminance();
      final contrast = ((a > b ? a : b) + .05) / ((a > b ? b : a) + .05);
      if (contrast >= 4.5) return candidate;
    }
    return foreground;
  }

  static Color nextForegroundOf(BuildContext context) {
    return _foregroundOn(_compositeOf(context, backgroundOf(context)));
  }

  static Color _compositeOf(BuildContext context, Color surface) {
    final backdrop =
        NoteGlassBackdrop.maybeOf(context) ??
        Theme.of(context).scaffoldBackgroundColor;
    return Color.alphaBlend(
      surface,
      toneMappedColor(backdrop, brightness: Theme.of(context).brightness),
    );
  }

  static Color _foregroundOn(Color color) => color.computeLuminance() > .179
      ? const Color(0xff171b23)
      : const Color(0xfff4f6fa);

  static Widget foregroundLayer(BuildContext context, Widget child) {
    final composite = _compositeOf(context, backgroundOf(context));
    return NoteGlassBackdrop(
      color: composite,
      foreground: _foregroundOn(composite),
      child: child,
    );
  }

  static Color borderOf(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark
      ? const Color(0x2effffff)
      : const Color(0x22171b23);

  @override
  Widget build(BuildContext context) {
    // The full-page library surface sits on an opaque, already blurred
    // wallpaper. Source-over with the neutral midpoint gives exactly
    // (1 - s) * backdrop + s * midpoint without reading the whole screen.
    if (backgroundBlurSigma == 0 &&
        paintBackground &&
        !_inheritsMotion &&
        reveal == 1 &&
        radius == 0 &&
        borderRadius == null) {
      final mid = _midtone(Theme.of(context).brightness);
      return ColoredBox(
        color: Color.from(
          alpha: _toneCompression,
          red: mid,
          green: mid,
          blue: mid,
        ),
        child: _material(context),
      );
    }
    final corners = borderRadius ?? BorderRadius.circular(radius);
    final route = ModalRoute.of(context);
    final motion =
        NoteMotionInteraction.motionOf(context) ??
        (route is PopupRoute ? route.animation : null);
    Widget surface(double progress, Widget material) => ClipRRect(
      borderRadius: corners,
      child: BackdropFilter(
        enabled: paintBackground && progress > 0,
        filter: filterFor(
          progress,
          sigma: backgroundBlurSigma,
          brightness: Theme.of(context).brightness,
        ),
        child: Opacity(opacity: reveal, child: material),
      ),
    );
    // Attaching the shared panel glass must not remount the toolbar or
    // reset its horizontal scroll position under the active command.
    if (!_inheritsMotion || motion == null) {
      return surface(reveal, _material(context));
    }
    return AnimatedBuilder(
      animation: motion,
      child: _material(context),
      builder: (_, child) => surface(motion.value, child!),
    );
  }

  Widget _material(BuildContext context) {
    final theme = Theme.of(context);
    final corners = borderRadius ?? BorderRadius.circular(radius);
    final effectiveSurface = materialColor ?? backgroundOf(context);
    final composite = _compositeOf(context, effectiveSurface);
    final foreground = _foregroundOn(composite);
    final darkSurface = foreground.computeLuminance() > .5;
    final accent = accentOf(context);
    final inputFill = foreground.withValues(alpha: darkSurface ? .08 : .05);
    return Material(
      color:
          materialColor ??
          (paintBackground ? backgroundOf(context) : Colors.transparent),
      elevation: 0,
      clipBehavior: Clip.antiAlias,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: corners,
        side: BorderSide(color: borderColor ?? borderOf(context)),
      ),
      child: Theme(
        data: theme.copyWith(
          // RawChip paints its translucent ink over a canvas Material.
          // Let that canvas reveal the shared glass rather than white paper.
          canvasColor: Colors.transparent,
          iconTheme: theme.iconTheme.copyWith(color: foreground),
          textSelectionTheme: theme.textSelectionTheme.copyWith(
            cursorColor: foreground,
          ),
          inputDecorationTheme: theme.inputDecorationTheme.copyWith(
            filled: true,
            fillColor: inputFill,
            labelStyle: TextStyle(color: foreground.withValues(alpha: .68)),
            hintStyle: TextStyle(color: foreground.withValues(alpha: .48)),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: foreground.withValues(alpha: .16)),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: accent, width: 1.5),
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: foreground.withValues(alpha: .16)),
            ),
          ),
          radioTheme: theme.radioTheme.copyWith(
            fillColor: WidgetStateProperty.resolveWith(
              (states) => states.contains(WidgetState.disabled)
                  ? foreground.withValues(alpha: .38)
                  : states.contains(WidgetState.selected)
                  ? accent
                  : foreground.withValues(alpha: .65),
            ),
          ),
          switchTheme: SwitchThemeData(
            thumbColor: WidgetStateProperty.resolveWith((states) {
              if (states.contains(WidgetState.disabled)) {
                return foreground.withValues(alpha: .32);
              }
              return states.contains(WidgetState.selected)
                  ? Colors.white
                  : foreground.withValues(alpha: .72);
            }),
            trackColor: WidgetStateProperty.resolveWith((states) {
              if (states.contains(WidgetState.selected)) {
                return states.contains(WidgetState.disabled)
                    ? accent.withValues(alpha: .38)
                    : accent;
              }
              return foreground.withValues(alpha: .14);
            }),
            trackOutlineColor: WidgetStateProperty.resolveWith(
              (states) => states.contains(WidgetState.selected)
                  ? Colors.transparent
                  : foreground.withValues(alpha: .16),
            ),
          ),
          sliderTheme: theme.sliderTheme.copyWith(
            activeTrackColor: accent,
            inactiveTrackColor: foreground.withValues(alpha: .18),
            thumbColor: Colors.white,
            overlayColor: accent.withValues(alpha: .14),
          ),
          textTheme: theme.textTheme.apply(
            bodyColor: foreground,
            displayColor: foreground,
          ),
          textButtonTheme: TextButtonThemeData(
            style: (theme.textButtonTheme.style ?? const ButtonStyle())
                .copyWith(
                  foregroundColor: WidgetStateProperty.resolveWith(
                    (states) => states.contains(WidgetState.disabled)
                        ? foreground.withValues(alpha: .38)
                        : foreground,
                  ),
                ),
          ),
          filledButtonTheme: FilledButtonThemeData(
            style: (theme.filledButtonTheme.style ?? const ButtonStyle())
                .copyWith(
                  backgroundColor: WidgetStateProperty.resolveWith((states) {
                    if (states.contains(WidgetState.disabled)) {
                      return foreground.withValues(alpha: .12);
                    }
                    return accent;
                  }),
                  foregroundColor: WidgetStateProperty.resolveWith((states) {
                    if (states.contains(WidgetState.disabled)) {
                      return foreground.withValues(alpha: .38);
                    }
                    return Colors.white;
                  }),
                ),
          ),
          chipTheme: theme.chipTheme.copyWith(
            color: WidgetStateProperty.resolveWith(
              (states) => states.contains(WidgetState.selected)
                  ? accent.withValues(alpha: darkSurface ? .28 : .16)
                  : foreground.withValues(alpha: .07),
            ),
            backgroundColor: foreground.withValues(alpha: .07),
            selectedColor: accent.withValues(alpha: darkSurface ? .28 : .16),
            secondarySelectedColor: accent.withValues(
              alpha: darkSurface ? .28 : .16,
            ),
            side: BorderSide(color: foreground.withValues(alpha: .12)),
            checkmarkColor: accent,
            labelStyle:
                (theme.chipTheme.labelStyle ?? theme.textTheme.labelLarge!)
                    .copyWith(color: foreground),
            secondaryLabelStyle:
                (theme.chipTheme.secondaryLabelStyle ??
                        theme.textTheme.labelLarge!)
                    .copyWith(color: foreground),
          ),
          dividerTheme: theme.dividerTheme.copyWith(
            color: foreground.withValues(alpha: .10),
          ),
          colorScheme: theme.colorScheme.copyWith(
            primary: accent,
            onPrimary: Colors.white,
            onSurface: foreground,
            onSurfaceVariant: foreground.withValues(alpha: .68),
            error: darkSurface
                ? noteDestructiveColor
                : noteDestructiveLightColor,
          ),
        ),
        child: DefaultTextStyle.merge(
          style: TextStyle(color: foreground),
          child: NoteGlassBackdrop(
            color: composite,
            foreground: foreground,
            child: child,
          ),
        ),
      ),
    );
  }
}

/// Icon grids use the same anchor placement and fade timing as text menus.
class NoteContentMenuButton<T> extends StatefulWidget {
  const NoteContentMenuButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.contentBuilder,
    required this.onSelected,
    this.toolbarBounds,
  });
  final String tooltip;
  final Widget icon;
  final Widget Function(BuildContext, ValueChanged<T>) contentBuilder;
  final ValueChanged<T> onSelected;
  final Rect? Function()? toolbarBounds;
  @override
  State<NoteContentMenuButton<T>> createState() =>
      _NoteContentMenuButtonState<T>();
}

class _NoteContentMenuButtonState<T> extends State<NoteContentMenuButton<T>> {
  bool opening = false;
  Future<void> open() async {
    final origin = ModalRoute.of(context);
    if (origin != null && !origin.isCurrent) return;
    final host = ToolbarPopoverHost.maybeOf(context);
    if (opening) {
      if (host == null) return;
      if (host.activeAnchor == widget.key) {
        host.dismiss();
        return;
      }
    }
    final onSelected = widget.onSelected;
    opening = true;
    try {
      final box = context.findRenderObject()! as RenderBox;
      var selected = false;
      final result = await showToolbarCommand<T>(
        context: context,
        anchor: MatrixUtils.transformRect(
          box.getTransformTo(null),
          Offset.zero & box.size,
        ),
        toolbar: widget.toolbarBounds?.call(),
        builder: (context, select) => IntrinsicWidth(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(8),
            child: widget.contentBuilder(context, (value) {
              final route = ModalRoute.of(context);
              if (selected || (route != null && !route.isCurrent)) return;
              selected = true;
              select(value);
            }),
          ),
        ),
      );
      if (mounted && result != null) {
        onSelected(result);
      }
    } finally {
      opening = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final host = ToolbarPopoverHost.maybeOf(context);
    final active =
        host?.paintSourceHighlight == true &&
        host!.activeAnchor != null &&
        host.activeAnchor == widget.key;
    final accent = NoteGlassSurface.accentOf(context);
    final button = IconButton(
      tooltip: widget.tooltip,
      icon: widget.icon,
      onPressed: open,
      style: active
          ? IconButton.styleFrom(
              foregroundColor: NoteGlassSurface.accentForegroundOf(context),
              backgroundColor: accent.withValues(alpha: .16),
              overlayColor: host.drawsSourceFeedback
                  ? Colors.transparent
                  : null,
              minimumSize: const Size.square(toolbarHighlightDiameter),
              maximumSize: const Size.square(toolbarHighlightDiameter),
              padding: const EdgeInsets.all(6),
              tapTargetSize: MaterialTapTargetSize.padded,
              shape: const CircleBorder(),
            )
          : host?.drawsSourceFeedback == true
          ? IconButton.styleFrom(overlayColor: Colors.transparent)
          : null,
    );
    return host == null ? button : ToolbarHold(onMenu: open, child: button);
  }
}
