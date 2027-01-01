part of 'editor_screen.dart';

typedef EditorImageRelay = ({
  NoteImageRequest request,
  NoteImageDraft draft,
  LibraryRepository destination,
  int epoch,
});

extension _EditorImageRelayActions on _EditorScreenState {
  Rect? _imageFitBounds() {
    final canvas = canvasKey.currentContext?.findRenderObject();
    if (canvas is! RenderBox || !canvas.hasSize) return null;
    final safe = MediaQuery.paddingOf(context)
        .deflateRect(Offset.zero & canvas.size);
    final bar = _window.geometry.boundsIn(canvas);
    if (bar == null || !safe.overlaps(bar)) return safe.deflate(12);
    final room = bar.width >= bar.height
        ? (bar.center.dy < safe.center.dy
              ? Rect.fromLTRB(safe.left, bar.bottom, safe.right, safe.bottom)
              : Rect.fromLTRB(safe.left, safe.top, safe.right, bar.top))
        : (bar.center.dx < safe.center.dx
              ? Rect.fromLTRB(bar.right, safe.top, safe.right, safe.bottom)
              : Rect.fromLTRB(safe.left, safe.top, bar.left, safe.bottom));
    return (room.shortestSide > 24 ? room : safe).deflate(12);
  }

  bool get _imageRelayActive =>
      mounted && (widget.relay?.request.active ?? false);

  void _initializeImageRelay() {
    if (settings['currentBrush'] case final Map saved) {
      try {
        _window.brush = BrushPreset.fromJson(Map<String, dynamic>.from(saved));
      } catch (_) {
        // Use the normal initial brush when the saved preset is invalid.
      }
    }
    _window.recentColors = (settings['recentBrushColors'] as List? ?? [])
        .whereType<int>()
        .toSet()
        .take(8)
        .toList();
    final tool = InputTool.values.firstWhere(
      (tool) =>
          tool.name == settings['pencilTool'] && tool != InputTool.disabled,
      orElse: () => InputTool.pen,
    );
    coordinator.selectPencilTool(tool);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_imageRelayActive) return;
      widget.relay!.request.setHistory(
        canUndo: () => _imageRelayHistoryIdle && editor.canUndo,
        canRedo: () => _imageRelayHistoryIdle && editor.canRedo,
        apply: (redo) {
          if (!_imageRelayHistoryIdle ||
              (redo ? !editor.canRedo : !editor.canUndo)) {
            return false;
          }
          final revision = editor.committedRevision;
          redo ? editor.redo() : editor.undo();
          return editor.committedRevision != revision;
        },
      );
    });
  }

  bool get _imageRelayHistoryIdle {
    if (!_imageRelayActive ||
        !_lifecycleActive ||
        busy ||
        _window.closing.value ||
        _window.held.isNotEmpty ||
        _activeEditorCommands != 0 ||
        _inputInFlight ||
        editor.hasTransaction ||
        coordinator.fingerState != FingerState.idle ||
        _toolsOpening ||
        _window.propertyTool != null ||
        _window.commandSession != null ||
        _selectionCommands.currentState?.activeAnchor != null) {
      return false;
    }
    final route = ModalRoute.of(context);
    if (route == null || !route.isCurrent) return false;
    final focus = FocusManager.instance.primaryFocus?.context;
    return !route.willHandlePopInternally &&
        (route.animation == null ||
            route.animation!.status == AnimationStatus.completed) &&
        focus?.widget is! EditableText &&
        focus?.findAncestorWidgetOfExactType<EditableText>() == null;
  }

  void _cancelImageRelay() {
    if (!mounted || widget.relay == null) return;
    _cancel();
    _hidePencilToolSwitch();
    widget.relay!.request.cancel();
    // The invitation owner removes this exact route when request.ended fires.
  }

  Future<void> _completeImageRelay({bool saveCopy = false}) async {
    final relay = widget.relay;
    if (relay == null ||
        !_imageRelayActive ||
        _relayWorking ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    if (_activeEditorCommands != 0) {
      showNotice(context, '请先完成当前编辑');
      return;
    }
    _setRelayWorking(true);
    try {
      await _settleDocumentInput();
      if (!mounted || !_imageRelayActive) return;
      if (saveCopy) {
        await relay.draft.saveCopy(
          editor.notebook,
          relay.destination,
          expectedRestoreEpoch: relay.epoch,
        );
        if (!mounted || !_imageRelayActive) return;
        showNotice(context, '已另存为笔记');
      } else {
        final png = await relay.draft.png(
          editor.page,
          active: () => _imageRelayActive,
        );
        if (!mounted || !_imageRelayActive) return;
        await relay.request.finish(png);
      }
    } catch (_) {
      if (mounted && _imageRelayActive) {
        showNotice(context, saveCopy ? '另存未完成，请重试' : '图片回传未完成，请重试或取消');
      }
    } finally {
      _setRelayWorking(false);
    }
  }

  List<Widget> _imageRelayPrimaryTools() => [
    ToolButton(
      key: const ValueKey('image-relay-cancel'),
      compact: true,
      icon: LucideIcons.arrowLeft,
      label: '取消图片编辑',
      onPressed: _imageRelayActive ? _cancelImageRelay : null,
    ),
    ToolButton(
      key: const ValueKey('image-relay-finish'),
      compact: true,
      icon: _relayWorking ? LucideIcons.hourglass : LucideIcons.check,
      label: _relayWorking ? '正在处理图片' : '完成并回传图片',
      onPressed: _imageRelayActive && !_relayWorking
          ? () => unawaited(_completeImageRelay())
          : null,
    ),
  ];

  Widget _imageRelaySaveTool() => ToolButton(
    key: const ValueKey('image-relay-save-copy'),
    icon: LucideIcons.notebookPen,
    label: '另存为笔记',
    onPressed: !_relayWorking && _imageRelayActive
        ? () => unawaited(_completeImageRelay(saveCopy: true))
        : null,
  );

  Widget _imageRelayGuard(Widget body) => PopScope(
    canPop: false,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) _cancelImageRelay();
    },
    child: body,
  );
}
