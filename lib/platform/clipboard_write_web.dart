import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'clipboard_owner.dart';
import 'incoming_file.dart';

/// Starts write synchronously in the copy gesture. ClipboardItem promises let
/// rendering finish afterwards without losing Safari's transient activation.
String? publishedClipboardRevision(String token) => null;

Future<void> publishClipboardSelection({
  required String token,
  String? text,
  Future<Uint8List> Function()? renderPng,
}) {
  try {
    if (!web.window.isSecureContext ||
        !web.window.navigator.hasProperty('clipboard'.toJS).toDart ||
        !web.window.navigator.clipboard.hasProperty('write'.toJS).toDart ||
        !web.window.navigator.clipboard.hasProperty('read'.toJS).toDart) {
      throw const ClipboardUnavailableException(
        '浏览器不支持系统复制，请使用 HTTPS 或 localhost。',
      );
    }
    final data = JSObject();
    if (renderPng != null) {
      final png = Future<Uint8List>(renderPng).then((bytes) {
        if (bytes.isEmpty || bytes.length > 16 * 1024 * 1024) {
          throw const ClipboardImageException('复制预览为空或超过 16 MiB。');
        }
        return bytes;
      });
      data.setProperty(
        'image/png'.toJS,
        _observedRepresentation(
          png.then(
            (bytes) => web.Blob(
              [bytes.toJS].toJS,
              web.BlobPropertyBag(type: 'image/png'),
            ),
          ),
        ),
      );
      data.setProperty(
        'text/html'.toJS,
        _observedRepresentation(
          png.then((bytes) => _htmlBlob(clipboardOwnerHtml(token, png: bytes))),
        ),
      );
    } else {
      if (text == null || text.isEmpty) {
        throw const ClipboardImageException('没有可复制的内容。');
      }
      data.setProperty(
        'text/html'.toJS,
        _htmlBlob(clipboardOwnerHtml(token, text: text)),
      );
      data.setProperty(
        'text/plain'.toJS,
        web.Blob([text.toJS].toJS, web.BlobPropertyBag(type: 'text/plain')),
      );
    }
    final item = web.ClipboardItem(data);
    return web.window.navigator.clipboard
        .write([item].toJS)
        .toDart
        .then<void>(
          (_) {},
          onError: (Object error, StackTrace stack) =>
              Error.throwWithStackTrace(_writeError(error), stack),
        );
  } catch (error, stack) {
    return Future.error(_writeError(error), stack);
  }
}

JSPromise<web.Blob> _observedRepresentation(Future<web.Blob> future) {
  final promise = future.toJS;
  // The writer may reject before consuming every MIME representation. Observe
  // each original rejection without replacing it: getType/write still fail.
  promise.callMethod<JSAny?>('catch'.toJS, ((JSAny? _) => null).toJS);
  return promise;
}

web.Blob _htmlBlob(String html) =>
    web.Blob([html.toJS].toJS, web.BlobPropertyBag(type: 'text/html'));

ClipboardImageException _writeError(Object error) =>
    error is ClipboardImageException
    ? error
    : const ClipboardImageException('未能写入系统剪贴板。应用内副本仍保留，请允许复制后重试。');
