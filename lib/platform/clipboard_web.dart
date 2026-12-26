import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter/services.dart';
import 'package:web/web.dart' as web;

import 'clipboard_content.dart';
import 'clipboard_owner.dart';
import 'clipboard_png_identity.dart';
import 'incoming_file.dart';

Future<String?> readClipboardRevision(MethodChannel unused) => Future.value();

web.Clipboard _clipboard() {
  if (!web.window.isSecureContext ||
      !web.window.navigator.hasProperty('clipboard'.toJS).toDart) {
    throw const ClipboardUnavailableException('粘贴需要 HTTPS 或 localhost 页面。');
  }
  return web.window.navigator.clipboard;
}

/// One user-triggered read supplies both image and text representations. Never
/// poll or issue a second image/text read across clipboard generations.
Future<ClipboardContent> readClipboardContent(
  MethodChannel unused, {
  String? internalToken,
}) async {
  try {
    final clipboard = _clipboard();
    if (!clipboard.hasProperty('read'.toJS).toDart) {
      if (!clipboard.hasProperty('readText'.toJS).toDart) {
        throw const ClipboardUnavailableException('浏览器不支持剪贴板读取，请使用导入。');
      }
      final text = (await clipboard.readText().toDart).toDart;
      return _textContent(text);
    }
    final items = (await clipboard.read().toDart).toDart;
    String? text;
    for (final item in items) {
      final types = item.types.toDart.map((type) => type.toDart).toSet();
      web.Blob? ownedHtml;
      if (internalToken != null && types.contains('text/html')) {
        try {
          final html = await item.getType('text/html').toDart;
          // Only inspect a full image representation after its bounded header
          // matches. The id alone does not prove an external editor left it intact.
          final header =
              (await html.slice(0, clipboardOwnerHeaderBytes).text().toDart)
                  .toDart;
          final template = web.HTMLTemplateElement()..innerHTML = header.toJS;
          final ids = template.content.querySelectorAll('[id]');
          for (var i = 0; i < ids.length; i++) {
            final element = ids.item(i) as web.Element;
            if (element.id == '$clipboardOwnerPrefix$internalToken') {
              ownedHtml = html;
              break;
            }
          }
        } catch (_) {
          // Ownership metadata is optional. A missing HTML representation must
          // not discard a readable system image or text, or reuse old objects.
          ownedHtml = null;
        }
      }
      final type = const [
        'image/png',
        'image/jpeg',
        'image/webp',
        'image/bmp',
        'image/x-ms-bmp',
      ].where(types.contains).firstOrNull;
      if (type != null) {
        final blob = await item.getType(type).toDart;
        if (blob.size == 0 || blob.size > 64 * 1024 * 1024) {
          throw const ClipboardImageException('剪贴板图片为空或超过 64 MiB 限制。');
        }
        final bytes = (await blob.arrayBuffer().toDart).toDart.asUint8List();
        String? ownerToken, ownedText;
        if (ownedHtml != null) {
          if (types.contains('text/plain')) {
            ownedText = await _readPlain(item);
          }
          // Our PNG is at most 16 MiB. A bounded HTML copy may contain its
          // base64 form. Compare decoded pixels because browsers may re-encode
          // the PNG representation without changing the selection preview.
          if (type == 'image/png' && ownedHtml.size <= 24 * 1024 * 1024) {
            final template = web.HTMLTemplateElement()
              ..innerHTML = (await ownedHtml.text().toDart);
            final root = template.content.querySelector(
              '[id="$clipboardOwnerPrefix$internalToken"]',
            );
            final elements = template.content.querySelectorAll('*');
            final image = root?.querySelector('img');
            if (root != null &&
                image != null &&
                elements.length == 2 &&
                root.children.length == 1 &&
                template.content.textContent?.trim().isEmpty == true) {
              final source = image.getAttribute('src');
              const prefix = 'data:image/png;base64,';
              if (source != null &&
                  source.startsWith(prefix) &&
                  source.length <=
                      prefix.length + ((clipboardPngMaxBytes + 2) ~/ 3) * 4) {
                try {
                  final embedded = base64Decode(
                    source.substring(prefix.length),
                  );
                  final identity = clipboardPngIdentity(embedded);
                  if (identity != null &&
                      identity == clipboardPngIdentity(bytes)) {
                    ownerToken = internalToken;
                  }
                } on FormatException {
                  // Malformed embedded PNG remains an ordinary system image.
                }
              }
            }
          }
        }
        final extension = switch (type) {
          'image/jpeg' => 'jpg',
          'image/webp' => 'webp',
          'image/bmp' || 'image/x-ms-bmp' => 'bmp',
          _ => 'png',
        };
        return ClipboardContent(
          image: IncomingFile(name: '粘贴图片.$extension', bytes: bytes),
          ownerToken: ownerToken,
          text: ownedText,
        );
      }
      if (ownedHtml != null && types.contains('text/plain')) {
        return ClipboardContent(
          ownerToken: internalToken,
          text: await _readPlain(item),
        );
      }
      if (text == null && types.contains('text/plain')) {
        text = await _readPlain(item);
      }
    }
    return _textContent(text);
  } catch (error, stack) {
    Error.throwWithStackTrace(_readError(error), stack);
  }
}

Future<String> _readPlain(web.ClipboardItem item) async {
  final blob = await item.getType('text/plain').toDart;
  if (blob.size > 400000) {
    throw const ClipboardImageException('剪贴板文字超过 10 万字符。');
  }
  final text = (await blob.text().toDart).toDart;
  _textContent(text);
  return text;
}

ClipboardContent _textContent(String? text) {
  if (text != null && text.length > 100000) {
    throw const ClipboardImageException('剪贴板文字超过 10 万字符。');
  }
  return ClipboardContent(text: text);
}

/// Existing image-only callers retain their entry point and capability error.
Future<IncomingFile?> readClipboardImage(MethodChannel channel) async {
  if (!_clipboard().hasProperty('read'.toJS).toDart) {
    throw const ClipboardImageException('此浏览器不支持图片剪贴板读取，请使用“导入图片”。');
  }
  return (await readClipboardContent(channel)).image;
}

ClipboardImageException _readError(Object error) {
  if (error is ClipboardImageException) return error;
  var name = '';
  try {
    name =
        (error as JSObject).getProperty<JSString?>('name'.toJS)?.toDart ?? '';
  } catch (_) {}
  final details = '$name $error'.toLowerCase();
  if (details.contains('notallowed') ||
      details.contains('security') ||
      details.contains('denied')) {
    return const ClipboardImageException('浏览器未允许读取剪贴板，请允许粘贴后重试。');
  }
  return const ClipboardImageException('无法读取剪贴板，请确认浏览器支持粘贴并重试。');
}
