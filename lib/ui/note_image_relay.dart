import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../data/library_repository.dart';
import '../data/note_image_draft.dart';
import '../platform/note_sync_controller.dart';
import 'common.dart';
import 'editor_screen.dart';
import 'library_screen.dart';
import 'note_dialog.dart';
import 'note_dialog_route.dart';

/// Only the main Note navigator receives invitations, never a second editor
/// window. The previous editor and its history stay below the temporary route.
class NoteImageRelayInbox extends StatefulWidget {
  const NoteImageRelayInbox({
    super.key,
    required this.repository,
    required this.child,
  });

  final LibraryRepository repository;
  final Widget child;

  @override
  State<NoteImageRelayInbox> createState() => _NoteImageRelayInboxState();
}

class _NoteImageRelayInboxState extends State<NoteImageRelayInbox> {
  NoteSyncController? _controller;
  NoteImageRequest? _request;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final controller = NoteSyncScope.maybeOf(context);
    if (controller == _controller) return;
    _disconnect();
    _controller = controller;
    controller?.onImageRequest = _receive;
  }

  void _disconnect() {
    if (_controller?.onImageRequest == _receive) {
      _controller?.onImageRequest = null;
    }
    _request?.cancel();
    _controller = null;
  }

  @override
  void dispose() {
    _disconnect();
    super.dispose();
  }

  Future<void> _receive(NoteSyncDevice sender, NoteImageRequest request) async {
    final controller = _controller;
    if (!mounted || _request != null || controller == null || !request.active) {
      request.cancel();
      return;
    }
    _request = request;
    final repository = widget.repository;
    final epoch = repository.restoreEpoch;
    bool active() =>
        mounted && request.active && repository.restoreEpoch == epoch;
    NoteImageDraft? draft;
    try {
      final accepted = await showNoteDialog<bool>(
        context: context,
        builder: (_) => _ImageInvitation(
          sender: controller.describeDevice(sender),
          request: request,
          accept: () async {
            final source = await request.accept();
            if (request.pickPage || !active()) return;
            final opened = await NoteImageDraft.open(source!);
            if (active()) {
              draft = opened;
            } else {
              await opened.close();
            }
          },
        ),
      );
      if (accepted != true || !active() || !mounted) return;
      final temporary = draft;
      final route = MaterialPageRoute<void>(
        builder: (_) => temporary == null
            ? LibraryScreen.forImageRelay(
                repository: repository,
                ended: request.ended,
                cancel: request.cancel,
                onSendPage: (page) async {
                  final png = await renderRelayPage(
                    repository,
                    page,
                    active: active,
                  );
                  if (active()) await request.finish(png);
                },
              )
            : EditorScreen(
                repository: temporary.repository,
                notebook: temporary.notebook,
                relay: (
                  request: request,
                  draft: temporary,
                  destination: repository,
                  epoch: epoch,
                ),
              ),
      );
      final navigator = Navigator.of(context, rootNavigator: true);
      final popped = navigator.push(route);
      // The SDK ends on receipt, cancellation, expiry or revocation. Never pop
      // whichever unrelated screen happens to be at the top at that time.
      unawaited(
        request.ended.then((_) {
          if (route.isActive) navigator.removeRoute(route);
        }),
      );
      await popped;
      request.cancel();
      await route.completed;
    } finally {
      request.cancel();
      _request = null;
      await draft?.close();
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _ImageInvitation extends StatefulWidget {
  const _ImageInvitation({
    required this.sender,
    required this.request,
    required this.accept,
  });
  final String sender;
  final NoteImageRequest request;
  final Future<void> Function() accept;

  @override
  State<_ImageInvitation> createState() => _ImageInvitationState();
}

class _ImageInvitationState extends State<_ImageInvitation> {
  bool _receiving = false;

  @override
  void initState() {
    super.initState();
    widget.request.ended.then((_) => _close(false));
  }

  void _close(bool accepted) {
    if (!mounted) return;
    final route = ModalRoute.of<bool>(context);
    if (route == null || !route.isActive) return;
    if (route.isCurrent) {
      Navigator.of(context).pop(accepted);
    } else {
      route.navigator?.removeRoute(route);
    }
  }

  Future<void> _accept() async {
    if (_receiving || !widget.request.active) return;
    setState(() => _receiving = true);
    try {
      await widget.accept();
      if (widget.request.active) _close(true);
    } catch (error) {
      if (mounted && widget.request.active) {
        showNotice(
          context,
          error is FormatException ? error.message : '无法接收图片，请重新邀请',
        );
      }
      widget.request.cancel();
    }
  }

  @override
  Widget build(BuildContext context) {
    final pick = widget.request.pickPage;
    return NoteDialog(
      title: pick ? '选一页回传？' : '编辑图片？',
      content: Text(
        _receiving
            ? '正在接收图片…'
            : pick
            ? '${widget.sender} 的 GlobalSend 请求一页笔记。只回传你选中的一页图片。'
            : '${widget.sender} 的 GlobalSend 邀请你编辑图片。对方可撤销或重做本次标注，完成后只回传图片。',
      ),
      actions: [
        TextButton(
          onPressed: widget.request.cancel,
          child: Text(_receiving ? '取消' : '拒绝'),
        ),
        if (!_receiving)
          FilledButton(onPressed: _accept, child: Text(pick ? '选择页面' : '开始编辑')),
      ],
    );
  }
}
