import 'dart:math' as math;

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../core/editor_controller.dart';
import '../core/ink.dart';
import '../data/media_service.dart';
import 'note_dialog.dart';
import 'note_painter.dart';
import 'retained_paper_paint.dart';

class InkReplayDialog extends StatefulWidget {
  const InkReplayDialog({
    super.key,
    required this.replay,
    required this.media,
    this.focus,
  });
  final InkReplay replay;
  final MediaService media;
  final Rect? focus;

  @override
  State<InkReplayDialog> createState() => _InkReplayDialogState();
}

class _InkReplayDialogState extends State<InkReplayDialog>
    with SingleTickerProviderStateMixin {
  final _pictures = InkRenderCache();
  late final _clock = AnimationController.unbounded(vsync: this);
  late final _limit = widget.replay.length;
  late int _index;
  late InkStep _step;
  late Widget _paper;
  int _run = 0;
  bool _playing = false;

  @override
  void initState() {
    super.initState();
    _index = _limit;
    _clock.value = _limit.toDouble();
    _prepare();
  }

  @override
  void dispose() {
    _clock.dispose();
    _pictures.dispose();
    super.dispose();
  }

  void _prepare() {
    _step = widget.replay.step(_index);
    _paper = RepaintBoundary(
      child: RetainedPaperPaint(
        painter: NotePainter(
          page: _step.paper,
          media: widget.media,
          inkCache: _pictures,
          allowBackgroundPreview: true,
        ),
      ),
    );
  }

  void _stop() {
    _run++;
    _clock.stop();
    _playing = false;
  }

  void _seek(double time) {
    _stop();
    final position = time.clamp(0.0, _limit.toDouble());
    if (position.floor() != _index) {
      _index = position.floor();
      _prepare();
    }
    _clock.value = position;
  }

  Future<void> _play() async {
    if (_playing) {
      setState(_stop);
      return;
    }
    if (_index == _limit) _seek(0);
    final run = ++_run;
    setState(() => _playing = true);
    try {
      while (_index < _limit) {
        final remaining = _index + 1 - _clock.value;
        await _clock
            .animateTo(
              _index + 1.0,
              duration: _step.playbackDuration * remaining,
            )
            .orCancel;
        if (!mounted || run != _run) return;
        setState(() {
          _index++;
          _prepare();
        });
      }
      setState(() => _playing = false);
    } on TickerCanceled {
      // Scrubbing or closing the dialog interrupts playback.
    }
  }

  @override
  Widget build(BuildContext context) => NoteDialog(
    width: 740,
    title: '笔迹时光机',
    titleTrailing: IconButton(
      tooltip: '关闭回看',
      icon: const Icon(LucideIcons.x, size: 18),
      onPressed: () => Navigator.of(context).pop(),
    ),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: (MediaQuery.sizeOf(context).height * .52).clamp(170.0, 570.0),
          width: double.infinity,
          child: InteractiveViewer(
            maxScale: 12,
            child: FittedBox(
              child: ClipRect(
                child: SizedBox.fromSize(
                  size: _area.size,
                  child: OverflowBox(
                    alignment: Alignment.topLeft,
                    minWidth: _step.paper.width,
                    maxWidth: _step.paper.width,
                    minHeight: _step.paper.height,
                    maxHeight: _step.paper.height,
                    child: Transform.translate(
                      offset: -_area.topLeft,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          _paper,
                          if (_step.stroke != null)
                            AnimatedBuilder(
                              animation: _clock,
                              builder: (_, _) {
                                final stroke = _step.partial(
                                  _clock.value - _index,
                                );
                                if (stroke == null) {
                                  return const SizedBox.shrink();
                                }
                                return CustomPaint(
                                  painter: NotePainter(
                                    page: _step.paper.copyWith(
                                      objects: [stroke],
                                    ),
                                    media: widget.media,
                                    backgroundEnabled: false,
                                  ),
                                );
                              },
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
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: Text(
                _step.label,
                style: Theme.of(context).textTheme.labelMedium,
              ),
            ),
            Text(
              '$_index / $_limit',
              style: Theme.of(context).textTheme.labelMedium,
            ),
          ],
        ),
        AnimatedBuilder(
          animation: _clock,
          builder: (_, _) => Slider(
            key: const ValueKey('ink-replay-time'),
            min: 0,
            max: _limit.toDouble(),
            value: _clock.value.clamp(0.0, _limit.toDouble()),
            onChanged: (v) => setState(() => _seek(v)),
          ),
        ),
        Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            IconButton(
              tooltip: '前一步',
              icon: const Icon(LucideIcons.stepBack, size: 19),
              onPressed: _index <= 0 && _clock.value == 0
                  ? null
                  : () =>
                        setState(() => _seek(_clock.value.ceilToDouble() - 1)),
            ),
            IconButton(
              tooltip: _playing ? '暂停回看' : '播放笔迹',
              icon: Icon(
                _playing ? LucideIcons.pause : LucideIcons.play,
                size: 21,
              ),
              onPressed: _play,
            ),
            IconButton(
              tooltip: '后一步',
              icon: const Icon(LucideIcons.stepForward, size: 19),
              onPressed: _index == _limit
                  ? null
                  : () => setState(() => _seek(_index + 1.0)),
            ),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: _index == _limit
                  ? null
                  : () {
                      _stop();
                      Navigator.of(context)
                          .pop(widget.replay.branch(_clock.value));
                    },
              child: const Text('从这里新建纸面'),
            ),
          ],
        ),
      ],
    ),
  );

  Rect get _area {
    final full = Offset.zero & widget.replay.current.size;
    final selected = widget.focus;
    if (selected == null) return full;
    final crop = selected
        .inflate(math.max(18.0, selected.longestSide * .15))
        .intersect(full);
    return crop.isEmpty ? full : crop;
  }
}
