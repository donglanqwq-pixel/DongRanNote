import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'note_menu.dart';
import 'menu_motion.dart';

const cardMenuScale = 1.2;
const cardMenuGap = 28.0;
const cardMenuAccent = Color(0xff3b82f6);
const _singleButtonMenuMinWidth = 88.0;

/// A non-modal connected menu. The actual source subtree is temporarily moved
/// into the root overlay; its state, input and hover feedback remain live.
class NoteCardMenuAnchor extends StatefulWidget {
  const NoteCardMenuAnchor({
    super.key,
    required this.child,
    this.radius = 8,
    this.matchSourceEdge = false,
  });
  final Widget child;
  final double radius;
  final bool matchSourceEdge;
  static NoteCardMenuAnchorState? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_CardContentScope>()?.owner ??
      context.findAncestorStateOfType<NoteCardMenuAnchorState>();
  @override
  State<NoteCardMenuAnchor> createState() => NoteCardMenuAnchorState();
}

class NoteCardMenuAnchorState extends State<NoteCardMenuAnchor>
    with
        SingleTickerProviderStateMixin,
        AutomaticKeepAliveClientMixin,
        WidgetsBindingObserver {
  static final _activeByView = <int, NoteCardMenuAnchorState>{};
  int _viewId = 0;
  NoteCardMenuAnchorState? get _active => _activeByView[_viewId];

  void _forgetActive() {
    if (identical(_active, this)) _activeByView.remove(_viewId);
  }

  final _origin = GlobalKey();
  final _wholeContent = GlobalKey();
  final _contentSlot = GlobalKey();
  final _escapeFocus = FocusNode(debugLabel: 'Connected menu');
  final _backdrop = BackdropKey();
  final _scrollPositions = <ScrollPosition>[];
  final _outsidePresses = <int, Offset>{};
  late final AnimationController _animation =
      AnimationController(
          vsync: this,
          duration: const Duration(milliseconds: 360),
          reverseDuration: const Duration(milliseconds: 280),
          animationBehavior: AnimationBehavior.preserve,
        )
        ..addListener(() {
          // Selection controls move the source even without a scroll event.
          if (_closing && !_detached) _scheduleMeasure();
          _refreshOverlay();
        })
        ..addStatusListener(_animationStatus);
  OverlayEntry? _entry;
  OverlayState? _overlay;
  RenderBox? _overlayBox;
  ModalRoute<dynamic>? _originRoute;
  LocalHistoryEntry? _history;
  bool _removingHistory = false;
  Completer<int?>? _result;
  _NoteCardMenuContentState? _content;
  WidgetBuilder? _menu;
  CapturedThemes? _themes;
  ThemeData? _sourceTheme;
  ButtonStyle? _sourceButtonStyle;
  Object? _tapGroup;
  Widget? _detachedSource;
  Color? _detachedBackground;
  bool _detached = false;
  MediaQueryData? _sourceMedia;
  FocusNode? _previousFocus;
  Rect _source = Rect.zero, _contentBounds = Rect.zero;
  Size _restSize = Size.zero;
  _CardMenuLayout? _geometry;
  bool _closing = false, _measureScheduled = false, _restoreFocus = false;
  bool _sourceHovered = false, _sourcePressed = false;
  bool _sourceEnabled = true;
  int _generation = 0;
  String _label = '';
  Drag? _scrollDrag;
  double _rowExtent = 48;
  bool _singleItem = false;
  bool _preferBelow = false;

  @override
  bool get wantKeepAlive => _entry != null;
  static bool dismissActive(
    BuildContext context, {
    bool includeClosing = true,
  }) {
    final active = _activeByView[View.of(context).viewId];
    if (active == null ||
        active._entry == null ||
        (!includeClosing && active._closing)) {
      return false;
    }
    active._close(null, restoreFocus: true);
    return true;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sourceEnabled =
        NoteMotionInteraction.enabledOf(context) &&
        TickerMode.valuesOf(context).enabled;
    // The nearest position can be replaced when a prebuilt scroll view becomes
    // active or changes physics. Track its inherited scope, not just its state.
    Scrollable.maybeOf(context);
    _bindScrollPositions();
    ModalRoute.isCurrentOf(context);
    _scheduleMeasure();
  }

  void _bindScrollPositions() {
    for (final position in _scrollPositions) {
      position.removeListener(_scheduleMeasure);
    }
    _scrollPositions.clear();
    context.visitAncestorElements((element) {
      if (element is StatefulElement && element.state is ScrollableState) {
        final position = (element.state as ScrollableState).position;
        if (!_scrollPositions.contains(position)) {
          _scrollPositions.add(position);
        }
      }
      return true;
    });
    for (final position in _scrollPositions) {
      position.addListener(_scheduleMeasure);
    }
  }

  @override
  void didUpdateWidget(NoteCardMenuAnchor oldWidget) {
    super.didUpdateWidget(oldWidget);
    _scheduleMeasure();
  }

  @override
  void didChangeMetrics() => _scheduleMeasure();

  @override
  void didChangeViewFocus(ui.ViewFocusEvent event) {
    // Commands run before the exit animation ends. Do not reactivate the
    // source window if the command or the user has switched views since.
    if (_closing &&
        event.state == ui.ViewFocusState.focused &&
        event.viewId != _viewId) {
      _restoreFocus = false;
    }
  }

  Rect? _globalBounds(GlobalKey key) {
    final box = key.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    final bounds = MatrixUtils.transformRect(
      box.getTransformTo(null),
      Offset.zero & box.size,
    );
    return bounds.isFinite ? bounds : null;
  }

  Offset get _overlayOrigin {
    final box = _overlayBox;
    return box?.attached == true
        ? box!.localToGlobal(Offset.zero)
        : Offset.zero;
  }

  void _scheduleMeasure() {
    if (_entry == null || _measureScheduled) return;
    _measureScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _measureScheduled = false;
      if (!mounted || _entry == null) return;
      final bounds = _globalBounds(_origin);
      var visible =
          _sourceEnabled &&
          bounds != null &&
          !bounds.isEmpty &&
          ModalRoute.isCurrentOf(context) != false;
      final media = MediaQuery.of(_overlay!.context);
      if (visible) visible = bounds.overlaps(Offset.zero & media.size);
      for (final position in _scrollPositions) {
        final box = position.context.notificationContext?.findRenderObject();
        if (box is RenderBox && box.attached && box.hasSize && bounds != null) {
          visible =
              visible &&
              bounds.overlaps(box.localToGlobal(Offset.zero) & box.size);
        }
      }
      if (!visible) {
        dismiss();
        return;
      }
      _source = bounds!.shift(-_overlayOrigin);
      _restSize = bounds.size;
      _contentBounds = (_globalBounds(_contentSlot) ?? bounds).shift(
        -bounds.topLeft,
      );
      _sourceMedia = MediaQuery.of(context);
      _refreshOverlay();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _refreshOverlay() => _entry?.markNeedsBuild();

  Future<int?> openMenu<T>({
    required List<PopupMenuEntry<T>> entries,
    required String label,
    bool preferBelow = false,
    bool isChoice = false,
    T? currentValue,
  }) {
    if (!mounted || entries.isEmpty) return Future.value(null);
    if (_entry != null && !_closing) {
      dismiss();
      return Future.value(null);
    }
    _label = label;
    _preferBelow = preferBelow;
    _singleItem = entries.whereType<PopupMenuItem<T>>().length == 1;
    _menu = (context) => ConstrainedBox(
      constraints: BoxConstraints(
        minWidth: _singleItem && widget.matchSourceEdge
            ? _singleButtonMenuMinWidth
            : noteCommandMenuMinWidth,
        maxWidth: 320,
      ),
      child: noteCommandMenuEntries<T>(
        entries: entries,
        onSelected: _select,
        isChoice: isChoice,
        currentValue: currentValue,
        minimumSingleItemHeight: _singleItem && widget.matchSourceEdge
            ? _restSize.height * cardMenuScale
            : 0,
      ),
    );
    _generation++;
    _result = Completer<int?>();
    if (_entry != null) {
      _closing = false;
      _animation.forward();
      _refreshOverlay();
      return _result!.future;
    }
    final bounds = _globalBounds(_origin);
    if (bounds == null || bounds.isEmpty) return Future.value(null);
    _bindScrollPositions();
    _overlay = Overlay.of(context, rootOverlay: true);
    _overlayBox = _overlay!.context.findRenderObject() as RenderBox?;
    // A retained source panel may stop its tickers before this exit finishes.
    _animation.resync(_overlay!);
    _originRoute = ModalRoute.of(context);
    _themes = InheritedTheme.capture(from: context, to: _overlay!.context);
    _sourceTheme = Theme.of(context);
    _sourceButtonStyle = TextButtonTheme.of(context).style;
    _tapGroup = null;
    context.visitAncestorElements((element) {
      final ancestor = element.widget;
      if (ancestor is TapRegion) {
        _tapGroup = ancestor.groupId;
        return false;
      }
      return true;
    });
    _sourceMedia = MediaQuery.of(context);
    _previousFocus = FocusManager.instance.primaryFocus;
    final style = Theme.of(context).textTheme.bodyLarge;
    _rowExtent = math.max(
      48,
      _sourceMedia!.textScaler.scale(style?.fontSize ?? 16) *
              (style?.height ?? 1.5) +
          24,
    );
    _restSize = bounds.size;
    _source = bounds.shift(-_overlayOrigin);
    _content = _contentSlot.currentContext
        ?.findAncestorStateOfType<_NoteCardMenuContentState>();
    final contentBounds = _globalBounds(_contentSlot) ?? bounds;
    _contentBounds = contentBounds.shift(-bounds.topLeft);
    _closing = false;
    _restoreFocus = false;
    _sourceHovered = false;
    _sourcePressed = false;
    _viewId = View.of(context).viewId;
    _active?.dismiss();
    _activeByView[_viewId] = this;
    _content?._lift();
    _entry = OverlayEntry(builder: _buildOverlay);
    setState(() {});
    updateKeepAlive();
    _overlay!.insert(_entry!);
    HapticFeedback.selectionClick();
    _installHistory();
    GestureBinding.instance.pointerRouter.addGlobalRoute(_outsidePointer);
    _animation.forward(from: 0);
    return _result!.future;
  }

  void _select(int index) => _close(index, restoreFocus: true);
  void _installHistory() {
    if (_originRoute == null || _history != null || _entry == null) return;
    final history = LocalHistoryEntry(
      impliesAppBarDismissal: false,
      onRemove: () {
        _history = null;
        if (_removingHistory || _entry == null) return;
        _close(null, restoreFocus: true);
        // Back continues to belong to this menu until its exit is complete.
        _installHistory();
      },
    );
    _history = history;
    _originRoute!.addLocalHistoryEntry(history);
  }

  void _removeHistory() {
    _removingHistory = true;
    _history?.remove();
    _history = null;
    _removingHistory = false;
  }

  void dismiss() => _close(null);
  void _close(int? index, {bool restoreFocus = false}) {
    if (_entry == null || _closing) return;
    _closing = true;
    _restoreFocus = restoreFocus;
    if (_result?.isCompleted == false) _result!.complete(index);
    // Dispatch the selected command now. Its caller's continuation runs before
    // the first reverse-animation frame, not after the exit duration.
    scheduleMicrotask(() {
      if (mounted && _entry != null && _closing) _animation.reverse();
    });
    _refreshOverlay();
  }

  void _animationStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && _closing) _finishClose();
  }

  void _finishClose() {
    final entry = _entry;
    if (entry == null) return;
    if (!_detached) {
      GestureBinding.instance.pointerRouter.removeGlobalRoute(_outsidePointer);
    }
    _outsidePresses.clear();
    _scrollDrag?.cancel();
    _scrollDrag = null;
    _entry = null;
    _removeHistory();
    entry.remove();
    entry.dispose();
    _content?._restore();
    _content = null;
    _forgetActive();
    if (mounted) {
      setState(() {});
      updateKeepAlive();
      final focus = _previousFocus;
      if (_restoreFocus) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted &&
              _restoreFocus &&
              _active == null &&
              focus?.context != null &&
              focus!.canRequestFocus) {
            focus.requestFocus();
          }
        });
      }
    }
    _geometry = null;
    if (_detached) {
      _animation.dispose();
      _escapeFocus.dispose();
    }
  }

  void _outsidePointer(PointerEvent event) {
    if (event.viewId != _viewId) return;
    final point = event.position - _overlayOrigin;
    final inside = _geometry?.path.contains(point) ?? _source.contains(point);
    final sourceHit = _geometry?.sourceArea.contains(point) ?? false;
    var hovered = _sourceHovered, pressed = _sourcePressed;
    if (event is PointerHoverEvent) hovered = sourceHit;
    if (event is PointerRemovedEvent) hovered = false;
    if (event is PointerDownEvent) pressed = sourceHit;
    if (event is PointerUpEvent || event is PointerCancelEvent) pressed = false;
    if (hovered != _sourceHovered || pressed != _sourcePressed) {
      _sourceHovered = hovered;
      _sourcePressed = pressed;
      _refreshOverlay();
    }
    if (event is PointerDownEvent && !inside) {
      _outsidePresses[event.pointer] = event.position;
    } else if (event is PointerMoveEvent) {
      final start = _outsidePresses[event.pointer];
      if (start != null && (event.position - start).distance > kTouchSlop) {
        _outsidePresses.remove(event.pointer);
      }
    } else if (event is PointerUpEvent) {
      if (_outsidePresses.remove(event.pointer) != null && !inside) dismiss();
    } else if (event is PointerCancelEvent) {
      _outsidePresses.remove(event.pointer);
    }
  }

  ScrollPosition? get _verticalScroll => !mounted
      ? null
      : _scrollPositions
            .where((p) => axisDirectionToAxis(p.axisDirection) == Axis.vertical)
            .firstOrNull;
  void _pointerSignal(PointerSignalEvent event) {
    final position = _verticalScroll;
    if (event is! PointerScrollEvent || position == null) return;
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      final direction = position.axisDirection == AxisDirection.up ? -1.0 : 1.0;
      position.pointerScroll(event.scrollDelta.dy * direction);
    });
  }

  void _startScroll(DragStartDetails details) {
    _scrollDrag = _verticalScroll?.drag(details, () => _scrollDrag = null);
  }

  Widget _buildOverlay(BuildContext overlayContext) {
    final media = MediaQuery.of(overlayContext);
    final safe = EdgeInsets.fromLTRB(
      math.max(media.padding.left, media.viewInsets.left) + 12,
      math.max(media.padding.top, media.viewInsets.top) + 12,
      math.max(media.padding.right, media.viewInsets.right) + 12,
      math.max(media.padding.bottom, media.viewInsets.bottom) + 12,
    );
    final scale = Curves.easeInOutCubic.transform(
      (_animation.value / .4).clamp(0.0, 1.0),
    );
    final reveal = Curves.easeInOutCubic.transform(
      ((_animation.value - .4) / .6).clamp(0.0, 1.0),
    );
    final layout = _CardMenuLayout(
      _source,
      safe,
      scale,
      reveal,
      widget.radius,
      widget.matchSourceEdge,
      _rowExtent,
      _singleItem && widget.matchSourceEdge,
      _preferBelow,
    );
    _geometry = layout;
    final active = _sourceEnabled && !_closing && _animation.isCompleted;
    final sourceChild =
        _detachedSource ??
        _content?._overlayChild() ??
        Semantics(
          key: _wholeContent,
          container: true,
          explicitChildNodes: true,
          child: widget.child,
        );
    final liveSource = Transform.scale(
      scale: 1 + .2 * scale,
      alignment: Alignment.topLeft,
      child: SizedBox.fromSize(
        key: const ValueKey('card-menu-live-source'),
        size: _restSize,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(widget.radius),
          child: Material(
            type: MaterialType.transparency,
            child: Stack(
              children: [
                Positioned(
                  left: _contentBounds.left,
                  right: _restSize.width - _contentBounds.right,
                  top: _contentBounds.top,
                  bottom: _restSize.height - _contentBounds.bottom,
                  child: _CardContentScope(
                    owner: this,
                    child: Builder(
                      builder: (liveContext) => Theme(
                        data: _sourceTheme!.copyWith(
                          hoverColor: Colors.transparent,
                          highlightColor: Colors.transparent,
                          splashColor: Colors.transparent,
                          splashFactory: NoSplash.splashFactory,
                        ),
                        child: TextButtonTheme(
                          data: TextButtonThemeData(
                            style: (_sourceButtonStyle ?? const ButtonStyle())
                                .copyWith(
                                  foregroundColor:
                                      WidgetStateProperty.resolveWith(
                                        (states) =>
                                            NoteGlassSurface.foregroundOf(
                                              liveContext,
                                            ).withValues(
                                              alpha:
                                                  states.contains(
                                                    WidgetState.disabled,
                                                  )
                                                  ? .38
                                                  : 1,
                                            ),
                                      ),
                                  backgroundColor: const WidgetStatePropertyAll(
                                    Colors.transparent,
                                  ),
                                  overlayColor: const WidgetStatePropertyAll(
                                    Colors.transparent,
                                  ),
                                ),
                          ),
                          child: sourceChild,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    return _themes!.wrap(
      Builder(
        builder: (context) => NoteGlassSurface.foregroundLayer(
          context,
          MediaQuery(
            data: (_sourceMedia ?? media).copyWith(size: media.size),
            child: TapRegion(
              groupId: _tapGroup,
              child: FocusScope(
                child: Focus(
                  autofocus: true,
                  focusNode: _escapeFocus,
                  onKeyEvent: (_, event) {
                    if (event is KeyDownEvent &&
                        event.logicalKey == LogicalKeyboardKey.escape) {
                      _close(null, restoreFocus: true);
                      return KeyEventResult.handled;
                    }
                    return KeyEventResult.ignored;
                  },
                  child: CustomPaint(
                    foregroundPainter: _CardOutlinePainter(layout),
                    child: CustomMultiChildLayout(
                      delegate: _LiveCardLayout(layout),
                      children: [
                        LayoutId(
                          id: _CardPart.glass,
                          child: IgnorePointer(
                            child: _CardGlass(
                              layout,
                              backdrop: _backdrop,
                              sourceBackground:
                                  _detachedBackground ??
                                  _content?.widget.background,
                              highlighted: _sourceHovered || _sourcePressed,
                            ),
                          ),
                        ),
                        LayoutId(
                          id: _CardPart.source,
                          child: NoteMotionInteraction(
                            enabled: !_detached && _sourceEnabled,
                            motion: _animation,
                            child: Listener(
                              onPointerSignal: _pointerSignal,
                              child: GestureDetector(
                                behavior: HitTestBehavior.translucent,
                                onVerticalDragStart: _verticalScroll == null
                                    ? null
                                    : _startScroll,
                                onVerticalDragUpdate: _verticalScroll == null
                                    ? null
                                    : (details) => _scrollDrag?.update(details),
                                onVerticalDragEnd: _verticalScroll == null
                                    ? null
                                    : (details) => _scrollDrag?.end(details),
                                onVerticalDragCancel: _verticalScroll == null
                                    ? null
                                    : () => _scrollDrag?.cancel(),
                                child: liveSource,
                              ),
                            ),
                          ),
                        ),
                        LayoutId(
                          id: _CardPart.menu,
                          child: IgnorePointer(
                            ignoring: !active,
                            child: ExcludeFocus(
                              excluding: !active,
                              child: ExcludeSemantics(
                                excluding: !active,
                                child: ClipPath(
                                  clipper: _CardBodyClip(layout),
                                  child: Opacity(
                                    opacity: reveal,
                                    child: Semantics(
                                      label: _label,
                                      explicitChildNodes: true,
                                      child: Material(
                                        type: MaterialType.transparency,
                                        child: KeyedSubtree(
                                          key: ValueKey(_generation),
                                          child: SizedBox(
                                            key: const ValueKey(
                                              'card-menu-items',
                                            ),
                                            child: Builder(builder: _menu!),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    for (final position in _scrollPositions) {
      position.removeListener(_scheduleMeasure);
    }
    if (_entry != null && _overlayBox?.attached == true) {
      GestureBinding.instance.pointerRouter.removeGlobalRoute(_outsidePointer);
      if (_result?.isCompleted == false) _result!.complete(null);
      // A command may remove its source immediately. Keep the actual overlay
      // subtree alive long enough to finish the same exit as every other menu.
      _detachedSource =
          _content?._overlayChild() ??
          Semantics(
            key: _wholeContent,
            container: true,
            explicitChildNodes: true,
            child: widget.child,
          );
      _detachedBackground = _content?.widget.background;
      _detached = true;
      _closing = true;
      _sourceHovered = false;
      _sourcePressed = false;
      // Disposal occurs during tree finalization; rebuild on the next frame.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_entry != null) {
          _refreshOverlay();
          if (_animation.isDismissed) {
            _finishClose();
          } else {
            _animation.reverse();
          }
        }
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    } else {
      if (_entry != null) {
        GestureBinding.instance.pointerRouter.removeGlobalRoute(
          _outsidePointer,
        );
        _entry!.remove();
        _entry!.dispose();
        _entry = null;
        if (_result?.isCompleted == false) _result!.complete(null);
      }
      _animation.dispose();
      _escapeFocus.dispose();
    }
    _removeHistory();
    _forgetActive();
    _scrollDrag?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final lifted = _entry != null;
    return IgnorePointer(
      ignoring: lifted,
      child: Opacity(
        opacity: lifted ? 0 : 1,
        child: RepaintBoundary(
          key: _origin,
          child: _CardContentScope(
            owner: this,
            child: lifted && _content == null
                ? SizedBox.fromSize(size: _restSize)
                : Semantics(
                    key: _wholeContent,
                    container: true,
                    explicitChildNodes: true,
                    child: widget.child,
                  ),
          ),
        ),
      ),
    );
  }
}

/// Only the actual content moves; the resting container material stays behind.
class NoteCardMenuContent extends StatefulWidget {
  const NoteCardMenuContent({super.key, required this.child, this.background});
  final Widget child;
  final Color? background;
  @override
  State<NoteCardMenuContent> createState() => _NoteCardMenuContentState();
}

class _NoteCardMenuContentState extends State<NoteCardMenuContent> {
  final _live = GlobalKey();
  bool _lifted = false;
  Size _size = Size.zero;
  NoteCardMenuAnchorState? _owner;
  void _lift() {
    final box = context.findRenderObject();
    if (box is RenderBox) _size = box.size;
    setState(() => _lifted = true);
  }

  void _restore() {
    if (mounted) setState(() => _lifted = false);
  }

  Widget _overlayChild() => Semantics(
    key: _live,
    container: true,
    explicitChildNodes: true,
    child: widget.child,
  );
  @override
  void didUpdateWidget(NoteCardMenuContent oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_lifted) _owner?._scheduleMeasure();
  }

  @override
  Widget build(BuildContext context) {
    _owner = context
        .dependOnInheritedWidgetOfExactType<_CardContentScope>()
        ?.owner;
    return RepaintBoundary(
      key: _owner?._contentSlot,
      child: _lifted ? SizedBox.fromSize(size: _size) : _overlayChild(),
    );
  }
}

class _CardContentScope extends InheritedWidget {
  const _CardContentScope({required this.owner, required super.child});
  final NoteCardMenuAnchorState owner;
  @override
  bool updateShouldNotify(_CardContentScope oldWidget) =>
      oldWidget.owner != owner;
}

Path connectedCardMenuPath(
  Rect card,
  Rect menu, {
  required bool horizontal,
  double cardRadius = 8,
  bool matchSourceEdge = false,
  double minimumThickness = 48,
}) {
  if (menu.isEmpty) {
    return Path()
      ..addRRect(RRect.fromRectAndRadius(card, Radius.circular(cardRadius)));
  }
  final normal = horizontal
      ? Offset(menu.center.dx > card.center.dx ? 1 : -1, 0)
      : Offset(0, menu.center.dy > card.center.dy ? 1 : -1);
  final tangent = horizontal ? const Offset(0, 1) : const Offset(1, 0);
  double dot(Offset p, Offset a) => p.dx * a.dx + p.dy * a.dy;
  final sourceCross = horizontal ? card.height : card.width;
  final menuCross = horizontal ? menu.height : menu.width;
  final fullEdge =
      matchSourceEdge || sourceCross <= minimumThickness + 2 * (cardRadius + 8);
  final half = math.min(
    menuCross / 2,
    fullEdge ? sourceCross / 2 : minimumThickness / 2,
  );
  final menuRadius = math.min(26.0, math.min(menu.width, menu.height) / 2);
  // A list button stays over its row while the panel slides in from the
  // window edge. Only the straight part of the facing edge can take the neck.
  final edgeRoom =
      menuCross / 2 - dot(menu.center - card.center, tangent).abs() - half;
  final nearRadius = math.min(menuRadius, math.max(0.0, edgeRoom - 8));
  RRect body(Rect rect, bool source) {
    final r = Radius.circular(source ? cardRadius : menuRadius);
    final facing = Radius.circular(
      source ? (fullEdge ? 0 : cardRadius) : nearRadius,
    );
    final facingRight = source ? normal.dx > 0 : normal.dx < 0;
    final facingBottom = source ? normal.dy > 0 : normal.dy < 0;
    return RRect.fromRectAndCorners(
      rect,
      topLeft: horizontal
          ? (!facingRight ? facing : r)
          : (!facingBottom ? facing : r),
      bottomLeft: horizontal
          ? (!facingRight ? facing : r)
          : (facingBottom ? facing : r),
      topRight: horizontal
          ? (facingRight ? facing : r)
          : (!facingBottom ? facing : r),
      bottomRight: horizontal
          ? (facingRight ? facing : r)
          : (facingBottom ? facing : r),
    );
  }

  final sourceEdge =
      dot(card.center, normal) + (horizontal ? card.width : card.height) / 2;
  final targetEdge =
      dot(menu.center, normal) - (horizontal ? menu.width : menu.height) / 2;
  final center = dot(card.center, tangent);
  final left = center - half, right = center + half;
  final neck = Path()
    ..addRect(Rect.fromLTRB(left, sourceEdge, right, targetEdge));
  for (final edge in [sourceEdge, targetEdge]) {
    if (edge == sourceEdge && fullEdge) continue;
    final room = edge == sourceEdge
        ? sourceCross / 2 - cardRadius - half
        : edgeRoom - nearRadius;
    final fillet = math.max(
      0.0,
      math.min(8.0, math.min((targetEdge - sourceEdge) / 2, room)),
    );
    if (fillet == 0) continue;
    final inward = edge == sourceEdge ? 1.0 : -1.0;
    for (final side in [-1.0, 1.0]) {
      final x = side < 0 ? left : right;
      neck.addPath(
        Path()
          ..moveTo(x, edge)
          ..lineTo(x + side * fillet, edge)
          ..arcToPoint(
            Offset(x, edge + inward * fillet),
            radius: Radius.circular(fillet),
            clockwise: side * inward < 0,
          )
          ..close(),
        Offset.zero,
      );
    }
  }
  final axes = Matrix4.identity()
    ..setEntry(0, 0, tangent.dx)
    ..setEntry(1, 0, tangent.dy)
    ..setEntry(0, 1, normal.dx)
    ..setEntry(1, 1, normal.dy);
  return Path.combine(
    PathOperation.union,
    Path.combine(
      PathOperation.union,
      Path()..addRRect(body(card, true)),
      neck.transform(axes.storage),
    ),
    Path()..addRRect(body(menu, false)),
  );
}

class _CardMenuLayout extends SingleChildLayoutDelegate {
  _CardMenuLayout(
    this.source,
    this.safe,
    this.scale,
    this.reveal,
    this.radius,
    this.matchSourceEdge,
    this.rowExtent,
    this.singleItem,
    this.preferBelow,
  );
  final Rect source;
  final EdgeInsets safe;
  final double scale, reveal, radius;
  final bool matchSourceEdge;
  final double rowExtent;
  final bool singleItem;
  final bool preferBelow;
  final changed = ValueNotifier(0);
  Rect card = Rect.zero, menu = Rect.zero;
  bool horizontal = true, positive = true;
  Size get liftedSize => source.size * cardMenuScale;
  double get corner => radius * (1 + .2 * scale);
  Path get sourceArea {
    final sourcePath = Path()
      ..addRRect(RRect.fromRectAndRadius(card, Radius.circular(corner)));
    if (menu.isEmpty) return sourcePath;
    final all = card.expandToInclude(menu);
    final bounds = horizontal
        ? Rect.fromLTRB(
            positive ? card.left : menu.right,
            all.top,
            positive ? menu.left : card.right,
            all.bottom,
          )
        : Rect.fromLTRB(
            all.left,
            positive ? card.top : menu.bottom,
            all.right,
            positive ? menu.top : card.bottom,
          );
    return Path.combine(PathOperation.intersect, path, Path()..addRect(bounds));
  }

  Path get path => connectedCardMenuPath(
    card,
    menu,
    horizontal: horizontal,
    cardRadius: corner,
    matchSourceEdge: matchSourceEdge,
    minimumThickness: rowExtent,
  );

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final width = math.max(0.0, constraints.maxWidth - safe.horizontal);
    final height = math.max(0.0, constraints.maxHeight - safe.vertical);
    final menuMinWidth = singleItem
        ? _singleButtonMenuMinWidth
        : noteCommandMenuMinWidth;
    // A short viewport (e.g. keyboard open) may not fit even one command.
    var verticalLimit = height - liftedSize.height - cardMenuGap;
    if (preferBelow) {
      final room = math.max(
        constraints.maxHeight - safe.bottom - source.center.dy,
        source.center.dy - safe.top,
      );
      verticalLimit = math.min(
        verticalLimit,
        room - liftedSize.height / 2 - cardMenuGap,
      );
    }
    horizontal =
        !(preferBelow && verticalLimit >= rowExtent) &&
        liftedSize.width + cardMenuGap + menuMinWidth <= width;
    return BoxConstraints(
      minWidth: !horizontal && matchSourceEdge
          ? math.min(liftedSize.width, width)
          : 0,
      minHeight: horizontal && matchSourceEdge
          ? math.min(liftedSize.height, height)
          : 0,
      maxWidth: horizontal
          ? math.min(320.0, width - liftedSize.width - cardMenuGap)
          : width,
      maxHeight: horizontal ? height : math.max(0.0, verticalLimit),
    );
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final available = Rect.fromLTRB(
      safe.left,
      safe.top,
      size.width - safe.right,
      size.height - safe.bottom,
    );
    var targetCard = Rect.fromCenter(
      center: source.center,
      width: !horizontal && singleItem
          ? math.min(
              available.width,
              math.max(liftedSize.width, childSize.width),
            )
          : liftedSize.width,
      height: horizontal && singleItem
          ? math.max(liftedSize.height, childSize.height)
          : liftedSize.height,
    );
    final after = horizontal
        ? available.right - targetCard.right
        : available.bottom - targetCard.bottom;
    final before = horizontal
        ? targetCard.left - available.left
        : targetCard.top - available.top;
    final required =
        (horizontal ? childSize.width : childSize.height) + cardMenuGap;
    positive = after >= required || (before < required && after >= before);
    var targetMenu = horizontal
        ? Rect.fromLTWH(
            positive
                ? targetCard.right + cardMenuGap
                : targetCard.left - cardMenuGap - childSize.width,
            targetCard.center.dy - childSize.height / 2,
            childSize.width,
            childSize.height,
          )
        : Rect.fromLTWH(
            targetCard.center.dx - childSize.width / 2,
            positive
                ? targetCard.bottom + cardMenuGap
                : targetCard.top - cardMenuGap - childSize.height,
            childSize.width,
            childSize.height,
          );
    if (preferBelow && !horizontal && targetMenu.width <= available.width) {
      targetMenu = targetMenu.shift(
        Offset(
          targetMenu.left.clamp(
                available.left,
                available.right - targetMenu.width,
              ) -
              targetMenu.left,
          0,
        ),
      );
    }
    final group = targetCard.expandToInclude(targetMenu);
    final shift = Offset(
      group.width > available.width
          ? available.center.dx - group.center.dx
          : group.left < available.left
          ? available.left - group.left
          : group.right > available.right
          ? available.right - group.right
          : 0,
      group.height > available.height
          ? available.center.dy - group.center.dy
          : group.top < available.top
          ? available.top - group.top
          : group.bottom > available.bottom
          ? available.bottom - group.bottom
          : 0,
    );
    targetCard = targetCard.shift(shift);
    targetMenu = targetMenu.shift(shift);
    card = Rect.lerp(source, targetCard, scale)!;
    menu = reveal == 0
        ? Rect.zero
        : horizontal
        ? Rect.fromLTWH(
            positive
                ? card.right + cardMenuGap * reveal
                : card.left - (cardMenuGap + childSize.width) * reveal,
            targetMenu.top,
            childSize.width * reveal,
            childSize.height,
          )
        : Rect.fromLTWH(
            targetMenu.left,
            positive
                ? card.bottom + cardMenuGap * reveal
                : card.top - (cardMenuGap + childSize.height) * reveal,
            childSize.width,
            childSize.height * reveal,
          );
    changed.value++;
    return menu.isEmpty ? targetMenu.topLeft : menu.topLeft;
  }

  @override
  bool shouldRelayout(_CardMenuLayout oldDelegate) => true;
}

enum _CardPart { glass, source, menu }

class _LiveCardLayout extends MultiChildLayoutDelegate {
  _LiveCardLayout(this.geometry);
  final _CardMenuLayout geometry;
  @override
  void performLayout(Size size) {
    final menuSize = layoutChild(
      _CardPart.menu,
      geometry.getConstraintsForChild(BoxConstraints.tight(size)),
    );
    final menuPosition = geometry.getPositionForChild(size, menuSize);
    layoutChild(
      _CardPart.source,
      BoxConstraints.tight(geometry.card.size / (1 + .2 * geometry.scale)),
    );
    positionChild(_CardPart.source, geometry.card.topLeft);
    positionChild(_CardPart.menu, menuPosition);
    layoutChild(_CardPart.glass, BoxConstraints.tight(size));
    positionChild(_CardPart.glass, Offset.zero);
  }

  @override
  bool shouldRelayout(_LiveCardLayout oldDelegate) => true;
}

class _CardMenuClip extends CustomClipper<Path> {
  _CardMenuClip(this.layout, {this.part = 0}) : super(reclip: layout.changed);
  final _CardMenuLayout layout;
  final int part;
  Path get source => Path()
    ..addRRect(
      RRect.fromRectAndRadius(layout.card, Radius.circular(layout.corner)),
    );
  @override
  Path getClip(Size size) => part == 1
      ? source
      : part == 2
      ? Path.combine(PathOperation.difference, layout.path, source)
      : layout.path;
  @override
  bool shouldReclip(_CardMenuClip oldClipper) => true;
}

class _CardBodyClip extends CustomClipper<Path> {
  _CardBodyClip(this.layout) : super(reclip: layout.changed);
  final _CardMenuLayout layout;
  @override
  Path getClip(Size size) {
    if (layout.menu.isEmpty) return Path();
    // The connected outline also contains the source card. Menu content must
    // remain inside the revealed menu body while that outline grows/shrinks.
    return Path.combine(
      PathOperation.intersect,
      layout.path,
      Path()..addRect(layout.menu),
    ).shift(-layout.menu.topLeft);
  }

  @override
  bool shouldReclip(_CardBodyClip oldClipper) => true;
}

class _CardSourceClip extends _CardMenuClip {
  _CardSourceClip(super.layout) : super(part: 1);
}

class _CardExtensionClip extends _CardMenuClip {
  _CardExtensionClip(super.layout) : super(part: 2);
}

class _CardGlass extends StatelessWidget {
  const _CardGlass(
    this.layout, {
    required this.backdrop,
    this.sourceBackground,
    required this.highlighted,
  });
  final _CardMenuLayout layout;
  final BackdropKey backdrop;
  final Color? sourceBackground;
  final bool highlighted;
  @override
  Widget build(BuildContext context) {
    final background = NoteGlassSurface.backgroundOf(context);
    Widget surface(int part, Color color, double progress) {
      final filtered = BackdropFilter(
        backdropGroupKey: progress == 1 ? backdrop : null,
        filter: NoteGlassSurface.filterFor(
          progress,
          brightness: Theme.of(context).brightness,
        ),
        child: ColoredBox(color: color),
      );
      if (part == 0) return filtered;
      return ClipPath(
        clipper: part == 1
            ? _CardSourceClip(layout)
            : _CardExtensionClip(layout),
        child: filtered,
      );
    }

    return Stack(
      fit: StackFit.expand,
      children: [
        ClipPath(
          clipper: _CardMenuClip(layout),
          child: BackdropGroup(
            backdropKey: backdrop,
            child: layout.reveal == 1
                ? surface(0, background, 1)
                : Stack(
                    fit: StackFit.expand,
                    children: [
                      surface(
                        1,
                        Color.lerp(
                          sourceBackground ?? background,
                          background,
                          layout.scale,
                        )!,
                        layout.scale,
                      ),
                      if (layout.reveal > 0)
                        surface(
                          2,
                          background.withValues(
                            alpha: background.a * layout.reveal,
                          ),
                          layout.reveal,
                        ),
                    ],
                  ),
          ),
        ),
        TweenAnimationBuilder<double>(
          tween: Tween(end: highlighted ? 1.0 : 0.0),
          duration: const Duration(milliseconds: 120),
          builder: (_, alpha, _) =>
              CustomPaint(painter: _CardSourceHighlightPainter(layout, alpha)),
        ),
      ],
    );
  }
}

class _CardSourceHighlightPainter extends CustomPainter {
  _CardSourceHighlightPainter(this.layout, this.alpha)
    : super(repaint: layout.changed);
  final _CardMenuLayout layout;
  final double alpha;
  @override
  void paint(Canvas canvas, Size size) => canvas.drawPath(
    layout.sourceArea,
    Paint()..color = const Color(0x14000000).withValues(alpha: 0.08 * alpha),
  );
  @override
  bool shouldRepaint(_CardSourceHighlightPainter oldDelegate) => true;
}

class _CardOutlinePainter extends CustomPainter {
  _CardOutlinePainter(this.layout) : super(repaint: layout.changed);
  final _CardMenuLayout layout;
  @override
  void paint(Canvas canvas, Size size) {
    final reveal = layout.reveal;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    final source = Path()
      ..addRRect(
        RRect.fromRectAndRadius(layout.card, Radius.circular(layout.corner)),
      );
    if (reveal > 0 && reveal < 1) {
      canvas.saveLayer(layout.path.getBounds().inflate(2), Paint());
    }
    if (reveal < 1) {
      canvas.drawPath(
        source,
        paint
          ..color = cardMenuAccent.withValues(
            alpha: layout.scale * (1 - reveal),
          ),
      );
    }
    if (reveal > 0) {
      canvas.drawPath(
        layout.path,
        paint
          ..blendMode = reveal == 1 ? BlendMode.srcOver : BlendMode.plus
          ..color = cardMenuAccent.withValues(alpha: layout.scale * reveal),
      );
    }
    if (reveal > 0 && reveal < 1) canvas.restore();
  }

  @override
  bool shouldRepaint(_CardOutlinePainter oldDelegate) => true;
}
