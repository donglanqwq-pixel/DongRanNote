import 'dart:typed_data';

import 'incoming_file.dart';

String? publishedClipboardRevision(String token) => null;

Future<void> publishClipboardSelection({
  required String token,
  String? text,
  Future<Uint8List> Function()? renderPng,
}) => Future.error(const ClipboardImageException('此平台不提供网页剪贴板写入接口。'));
