import 'dart:typed_data';

import '../core/editor_controller.dart';
import '../core/models.dart';
import '../platform/clipboard_content.dart';
import '../platform/clipboard_png_identity.dart';
import '../platform/incoming_file.dart';

typedef ClipboardReader = Future<ClipboardContent> Function({
  String? internalToken,
});
typedef ClipboardPublisher = Future<void> Function({
  required String token,
  String? text,
  Future<Uint8List> Function()? renderPng,
});

class ClipboardPaste {
  const ClipboardPaste.objects()
    : objects = true,
      content = const ClipboardContent();
  const ClipboardPaste.system(this.content) : objects = false;
  final bool objects;
  final ClipboardContent content;
}

class _CopyStamp {
  _CopyStamp(this.revision, this.text) : token = newId('clipboard');
  final int revision;
  final String token;
  final String? text;
  String? imageDigest;
  String? systemRevision;
  String? revisionBeforePublish;
  bool ready = false;
  Object? error;
}

/// Freshness is established by a native generation or a marker in a real Web
/// clipboard representation, never by content equality or elapsed wall time.
class EditorClipboardAccess {
  EditorClipboardAccess({
    required this.read,
    required this.readRevision,
    required this.publish,
    required this.web,
    this.nativePublish = false,
    this.publishedRevision,
  });
  final ClipboardReader read;
  final Future<String?> Function() readRevision;
  final ClipboardPublisher publish;
  final bool web;
  final bool nativePublish;
  final String? Function(String token)? publishedRevision;
  static final _copies = Expando<_CopyStamp>();

  Future<void> captureCopy(
    EditorClipboard clipboard, {
    String? text,
    Future<Uint8List> Function()? renderPng,
  }) async {
    final stamp = _CopyStamp(clipboard.revision, text);
    _copies[clipboard] = stamp;
    // Start this read before publishing, without delaying publication itself:
    // the publisher must see copies in their original user-action order.
    final baseline = nativePublish && !web
        ? readRevision().catchError((Object _) => null)
        : null;
    try {
      if (web || nativePublish) {
        // publish starts navigator.clipboard.write before awaiting rendering.
        await publish(
          token: stamp.token,
          text: text,
          renderPng: renderPng == null
              ? null
              : () async {
                  final bytes = await renderPng();
                  // This is clipboard payload integrity, not an age/content-equality
                  // heuristic: an external rich editor may preserve our old HTML id.
                  stamp.imageDigest = clipboardPngIdentity(bytes);
                  return bytes;
                },
        );
        if (!web) stamp.systemRevision = publishedRevision?.call(stamp.token);
      } else {
        stamp.systemRevision = await readRevision();
      }
    } catch (error) {
      stamp.error = error;
      rethrow;
    } finally {
      stamp.revisionBeforePublish = await baseline;
      stamp.ready = true;
    }
  }

  Future<ClipboardPaste> latest(EditorClipboard clipboard) async {
    var stamp = _copies[clipboard];
    if (stamp?.revision != clipboard.revision || clipboard.isEmpty) {
      stamp = null;
    }
    if (stamp != null && !stamp.ready) {
      throw const ClipboardImageException('正在复制，请稍后粘贴。');
    }
    if (!web && stamp?.systemRevision != null && stamp!.error == null) {
      final current = await readRevision();
      if (current != null && current == stamp.systemRevision) {
        return const ClipboardPaste.objects();
      }
    }
    ClipboardContent content;
    try {
      content = await read(
        internalToken: stamp?.error == null ? stamp?.token : null,
      );
    } on ClipboardUnavailableException {
      if (!clipboard.isEmpty) return const ClipboardPaste.objects();
      rethrow;
    }
    if (stamp != null &&
        stamp.error == null &&
        content.ownerToken == stamp.token &&
        (stamp.text != null
            ? content.image == null && content.text == stamp.text
            : stamp.imageDigest != null &&
                  content.image != null &&
                  (content.text?.isEmpty ?? true) &&
                  clipboardPngIdentity(content.image!.bytes) ==
                      stamp.imageDigest)) {
      return const ClipboardPaste.objects();
    }
    if (!content.isEmpty) {
      final newNativeContent =
          !web &&
          nativePublish &&
          stamp?.revisionBeforePublish != null &&
          content.revision != null &&
          content.revision != stamp!.revisionBeforePublish;
      if (stamp?.error != null && !newNativeContent) {
        throw const ClipboardImageException('上次系统复制未完成，请重新复制选区后再粘贴。');
      }
      return ClipboardPaste.system(content);
    }
    if (!clipboard.isEmpty) return const ClipboardPaste.objects();
    return ClipboardPaste.system(content);
  }
}
