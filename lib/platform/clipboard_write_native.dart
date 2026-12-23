import 'package:flutter/services.dart';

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
  final revision = await const MethodChannel('lightweight_notes/files')
      .invokeMethod<String>('writeClipboard', {
        'token': token,
        'text': text,
        'png': png,
      });
  if (generation == _publicationGeneration) {
    _published = revision == null ? null : (token: token, revision: revision);
  }
}
