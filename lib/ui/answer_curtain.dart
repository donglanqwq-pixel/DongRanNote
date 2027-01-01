import 'dart:math' as math;

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import 'app_theme.dart';
import 'common.dart';
import 'toolbar_geometry.dart';

/// A transient screen-space cover for one editor pane.
///
/// Mount with Positioned.fill above that pane's reading/canvas content. Revealed
/// space passes input through; the covered space keeps blocking input even while
/// a long press temporarily makes it transparent.
class AnswerCurtain extends StatefulWidget {
  const AnswerCurtain({
    super.key,
    required this.onClose,
    this.toolbar,
    this.safeInsets,
  });

  final FloatingToolbarGeometry? toolbar;
  final EdgeInsets? safeInsets;

  final VoidCallback onClose;

  @override
  State<AnswerCurtain> createState() => _AnswerCurtainState();
}

class _AnswerCurtainState extends State<AnswerCurtain>
    with WidgetsBindingObserver {
  static const _handleHeight = 48.0;
  final _pointers = <int>{};
  double _revealed = 0;
  bool _peeking = false;
  bool _holdAllowed = false;
  bool _active = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    _active = state == null || state == AppLifecycleState.resumed;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _active = state == AppLifecycleState.resumed;
    if (!_active) {
      _pointers.clear();
      _holdAllowed = false;
      _stopPeek();
    }
  }

  void _stopPeek() {
    if (_peeking) setState(() => _peeking = false);
  }

  void _release(PointerEvent event) {
    _pointers.remove(event.pointer);
    _holdAllowed = false;
    _stopPeek();
  }

  void _moveEdge(double value, double limit) {
    if (!_active || _peeking) return;
    setState(() => _revealed = value.clamp(0.0, limit));
  }

  Widget _peekRegion(Widget child) => Listener(
    behavior: HitTestBehavior.opaque,
    onPointerDown: (event) {
      if (_pointers.isEmpty) _holdAllowed = _active;
      _pointers.add(event.pointer);
      if (_pointers.length > 1) {
        _holdAllowed = false;
        _stopPeek();
      }
    },
    onPointerUp: _release,
    onPointerCancel: _release,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onLongPressStart: (_) {
        if (_active && _holdAllowed && _pointers.length == 1) {
          setState(() => _peeking = true);
        }
      },
      onLongPressEnd: (_) => _stopPeek(),
      onLongPressCancel: _stopPeek,
      child: child,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final padding = widget.safeInsets ?? MediaQuery.paddingOf(context);
    final surface = noteSurfaceColor(Theme.of(context).brightness);
    final foreground = Theme.of(context).colorScheme.onSurface;
    return RepaintBoundary(
      child: LayoutBuilder(
        builder: (context, bounds) {
          final limit = math.max(
            0.0,
            bounds.maxHeight - _handleHeight - padding.bottom,
          );
          final edge = _revealed.clamp(0.0, limit);
          final gripTop = math.max(edge, padding.top);
          Widget draggable(Widget child) => GestureDetector(
            behavior: HitTestBehavior.opaque,
            onVerticalDragUpdate: (details) => _moveEdge(
              _revealed.clamp(0.0, limit) + details.delta.dy,
              limit,
            ),
            onVerticalDragCancel: _stopPeek,
            child: child,
          );

          return Stack(
            children: [
              Positioned(
                top: edge,
                left: 0,
                right: 0,
                bottom: 0,
                child: _peekRegion(
                  Opacity(
                    key: const ValueKey('answer-curtain-opacity'),
                    opacity: _peeking ? 0 : 1,
                    child: DecoratedBox(
                      key: const ValueKey('answer-curtain-cover'),
                      decoration: BoxDecoration(
                        color: surface,
                        border: Border(
                          top: BorderSide(
                            color: foreground.withValues(alpha: .22),
                          ),
                        ),
                      ),
                      // The entire leading edge stays draggable even if the
                      // grip needs to move past a toolbar button.
                      child: Align(
                        alignment: Alignment.topCenter,
                        child: Padding(
                          padding: EdgeInsets.only(top: gripTop - edge),
                          child: draggable(
                            const SizedBox(
                              width: double.infinity,
                              height: _handleHeight,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              Positioned.fill(
                child: Flow(
                  delegate: ToolbarHandleLayout(
                    toolbar: widget.toolbar,
                    padding: padding,
                    side: _handleHeight,
                    centers: [
                      Offset(
                        bounds.maxWidth - padding.right - 32,
                        padding.top + 32,
                      ),
                      Offset(bounds.maxWidth / 2, gripTop + _handleHeight / 2),
                    ],
                  ),
                  children: [
                    Material(
                      color: surface,
                      shape: noteSurfaceShape,
                      child: ToolButton(
                        icon: LucideIcons.x,
                        label: '关闭答案幕布',
                        onPressed: widget.onClose,
                      ),
                    ),
                    Semantics(
                      key: const ValueKey('answer-curtain-handle'),
                      label: '答案幕布',
                      hint: '上下拖动显露或遮住答案，长按暂时查看',
                      value:
                          '${limit == 0 ? 0 : (edge / limit * 100).round()}%',
                      increasedValue: '显露更多',
                      decreasedValue: '遮住更多',
                      onIncrease: () => _moveEdge(edge + 48, limit),
                      onDecrease: () => _moveEdge(edge - 48, limit),
                      child: MouseRegion(
                        cursor: SystemMouseCursors.resizeUpDown,
                        child: _peekRegion(
                          draggable(
                            Opacity(
                              opacity: _peeking ? 0 : 1,
                              child: Icon(
                                LucideIcons.gripHorizontal,
                                size: 24,
                                color: foreground.withValues(alpha: .65),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
