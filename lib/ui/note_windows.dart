import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../data/library_repository.dart';
import '../data/note_sync_editor_guard.dart';

/// The implicit view and each extra HWND share the repository and sync owner
/// above this anchor. A view owns only its navigation and editor state.
class NoteWindows extends StatefulWidget {
  const NoteWindows({super.key, required this.child, required this.editorApp});

  final Widget child;
  final Widget Function(Widget editor) editorApp;

  static bool get supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

  static NoteWindowsState? of(BuildContext context) {
    // Only the desktop entry point mounts this host. Tests can also mount one
    // explicitly to exercise desktop menus at phone-sized viewports.
    if (!kDebugMode && !supported) return null;
    return context.findAncestorStateOfType<NoteWindowsState>();
  }

  /// Coordinate a library action only with editors it can affect. The editor
  /// hosting its own settings already supplies a save barrier for both panes.
  static Future<T> withOtherEditors<T>(
    BuildContext context,
    LibraryRepository repository,
    Future<T> Function() action, {
    Iterable<String>? notes,
    Iterable<String> folders = const [],
  }) {
    final host = of(context);
    if (host == null || host._notes.isEmpty && host._opening.isEmpty) {
      return action();
    }
    final ownView = View.of(context).viewId;
    final affectedFolders = repository.folderSubtreeIds(folders);
    final ids = {
      for (final id in {...host._notes.keys, ...host._opening.keys})
        if (host._notes[id]?.viewId != ownView &&
            (notes == null ||
                notes.contains(id) ||
                affectedFolders.contains(
                  repository.catalogEntry(id)?.folderId,
                )))
          id,
    };
    if (ids.isEmpty) return action();
    final guard = NoteSyncEditorGuard.forRepository(repository);
    return guard.withSavedEditors(ids, () async {
      guard.beforePublish(ids);
      return await action();
    });
  }

  @override
  State<NoteWindows> createState() => NoteWindowsState();
}

typedef _OpenNote = ({
  int viewId,
  VoidCallback activate,
  Future<bool> Function() prepareToClose,
});

class NoteWindowsState extends State<NoteWindows> with WidgetsBindingObserver {
  static const _channel = MethodChannel('lightweight_notes/note_windows');
  final _notes = <String, _OpenNote>{};
  final _opening = <String, Completer<void>>{};
  final _children = <int, Widget>{};
  final _awaitingView = <int, Completer<void>>{};
  int focusedView = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _channel.setMethodCallHandler(_onHostCall);
  }

  @override
  void dispose() {
    _channel.setMethodCallHandler(null);
    WidgetsBinding.instance.removeObserver(this);
    for (final pending in [..._opening.values, ..._awaitingView.values]) {
      pending.complete();
    }
    _awaitingView.clear();
    _opening.clear();
    super.dispose();
  }

  @override
  void didChangeViewFocus(ui.ViewFocusEvent event) {
    if (event.state == ui.ViewFocusState.focused) focusedView = event.viewId;
  }

  @override
  void didChangeMetrics() {
    if (_awaitingView.isEmpty) return;
    for (final view in WidgetsBinding.instance.platformDispatcher.views) {
      _awaitingView.remove(view.viewId)?.complete();
    }
  }

  Future<Object?> _onHostCall(MethodCall call) async {
    final id = (call.arguments as Map)['viewId'] as int;
    switch (call.method) {
      case 'prepareToClose':
        final editor = _notes.values.where((n) => n.viewId == id).firstOrNull;
        return editor == null || await editor.prepareToClose();
      case 'closed':
        _detach(id);
        return null;
      default:
        throw MissingPluginException();
    }
  }

  void _detach(int id) {
    _awaitingView.remove(id)?.complete();
    _notes.removeWhere((_, note) => note.viewId == id);
    if (focusedView == id) focusedView = 0;
    if (_children.containsKey(id)) setState(() => _children.remove(id));
  }

  /// Reserve before the first catalog read, including while another window is
  /// choosing its second pane. A duplicate request waits for that same editor.
  bool beginOpen(String noteId) {
    final pending = _opening[noteId];
    if (pending != null || _notes.containsKey(noteId)) {
      unawaited(_activate(noteId, pending?.future));
      return false;
    }
    _opening[noteId] = Completer<void>();
    return true;
  }

  void endOpen(String noteId) => _opening.remove(noteId)?.complete();

  Future<void> _activate(String noteId, Future<void>? opening) async {
    if (opening != null) await opening;
    final note = _notes[noteId];
    if (!mounted || note == null) return;
    final focused = await _channel.invokeMethod<bool>('focus', {
      'viewId': note.viewId,
    });
    if (mounted && focused == true && _notes[noteId] == note) {
      focusedView = note.viewId;
      note.activate();
    }
  }

  void register(
    String noteId, {
    required int viewId,
    required VoidCallback activate,
    required Future<bool> Function() prepareToClose,
  }) {
    _notes[noteId] = (
      viewId: viewId,
      activate: activate,
      prepareToClose: prepareToClose,
    );
    endOpen(noteId);
  }

  void unregister(String noteId, int viewId) {
    if (_notes[noteId]?.viewId == viewId) _notes.remove(noteId);
  }

  Future<void> openWindow(String title, Widget editor) async {
    final dispatcher = WidgetsBinding.instance.platformDispatcher;
    final id = await _channel.invokeMethod<int>('create', {
      'engineId': dispatcher.engineId,
      'title': _title(title),
    });
    if (id == null || id <= 0) throw StateError('无法创建笔记窗口');
    try {
      if (!dispatcher.views.any((view) => view.viewId == id)) {
        final ready = _awaitingView[id] = Completer<void>();
        await ready.future.timeout(const Duration(seconds: 5));
      }
      if (!mounted || !dispatcher.views.any((view) => view.viewId == id)) {
        throw StateError('笔记窗口已关闭');
      }
      setState(() => _children[id] = widget.editorApp(editor));
      await WidgetsBinding.instance.endOfFrame;
      if (mounted && _children.containsKey(id)) {
        await _channel.invokeMethod<bool>('show', {'viewId': id});
      }
    } catch (_) {
      await close(id);
      rethrow;
    }
  }

  String _title(String title) => '$title · 冬冉Note';

  Future<void> setTitle(int id, String title) => _channel.invokeMethod<void>(
    'setTitle',
    {'viewId': id, 'title': _title(title)},
  );

  Future<bool> close(int id) async {
    final closed = await _channel.invokeMethod<bool>('destroy', {'viewId': id});
    if (closed == true && mounted) _detach(id);
    return closed == true;
  }

  @override
  Widget build(BuildContext context) => ViewAnchor(
    view: ViewCollection(
      views: [
        for (final view in WidgetsBinding.instance.platformDispatcher.views)
          if (_children[view.viewId] case final app?)
            View(key: ValueKey(view.viewId), view: view, child: app),
      ],
    ),
    child: widget.child,
  );
}
