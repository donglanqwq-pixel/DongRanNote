import 'package:flutter/services.dart';

import 'incoming_file.dart';

({String token, String revision})? _published;
int _publicationGeneration = 0;
String? publishedClipboardRevision(String token) =>
    _published?.token == token ? _published?.revision : null;

Future<void> publishClipboardSelection({
  required String token,
  String? text,
  Future<Uint8List> Function()? renderPng,
}) async {
  final generation = ++_publicationGeneration;
  final png = renderPng == null ? null : await renderPng();
  if (generation != _publicationGeneration) return;
  String? revision;
  try {
    revision = await const MethodChannel('lightweight_notes/files')
        .invokeMethod<String>('writeClipboard', {
          'token': token,
          'text': text,
          'png': png,
        });
  } on MissingPluginException {
    throw const ClipboardImageException('当前版本无法写入系统剪贴板');
  } on PlatformException catch (error) {
    throw ClipboardImageException(
      error.code.startsWith('clipboard_') && error.message != null
          ? error.message!
          : '系统未能写入剪贴板',
    );
  }
  if (generation == _publicationGeneration) {
    _published = revision == null ? null : (token: token, revision: revision);
  }
}
