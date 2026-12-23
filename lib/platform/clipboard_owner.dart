import 'dart:convert';
import 'dart:typed_data';

const clipboardOwnerPrefix = 'dongrannote-clipboard-';
const clipboardOwnerHeaderBytes = 4096;

String clipboardOwnerHtml(String token, {String? text, Uint8List? png}) {
  if (!RegExp(r'^[a-zA-Z0-9_-]{1,128}$').hasMatch(token)) {
    throw ArgumentError.value(token, 'token');
  }
  final body = png == null
      ? const HtmlEscape().convert(text ?? '').replaceAll('\n', '<br>')
      : '<img src="data:image/png;base64,${base64Encode(png)}">';
  return '<div id="$clipboardOwnerPrefix$token">$body</div>';
}
