import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'incoming_file.dart';
import 'clipboard_content.dart';

Future<IncomingFile?> readClipboardImage(MethodChannel channel) async {
  try {
    final result = await channel.invokeMapMethod<dynamic, dynamic>(
      'clipboardImage',
    );
    return result == null ? null : IncomingFile.fromMap(result);
  } on MissingPluginException {
    throw const ClipboardImageException('当前平台未提供图片剪贴板接口，请使用“导入图片”。');
  } on PlatformException catch (error) {
    throw ClipboardImageException(error.message ?? '系统拒绝读取剪贴板图片，请检查粘贴权限。');
  }
}

Future<String?> readClipboardRevision(MethodChannel channel) async {
  try {
    final value = await channel.invokeMethod<dynamic>('clipboardRevision');
    if (value == null) return null;
    if (value is! String || value.length > 256) {
      throw const FormatException('剪贴板版本格式无效');
    }
    return value;
  } on MissingPluginException {
    return null;
  } on PlatformException catch (error) {
    throw ClipboardImageException(error.message ?? '系统拒绝读取剪贴板版本。');
  }
}

Future<ClipboardContent> readClipboardContent(
  MethodChannel channel, {
  String? internalToken,
}) async {
  try {
    final value = await channel.invokeMapMethod<dynamic, dynamic>(
      'clipboardContent',
    );
    return value == null
        ? const ClipboardContent()
        : ClipboardContent.fromMap(value);
  } on MissingPluginException {
    if (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS) {
      throw const ClipboardUnavailableException('当前平台未提供剪贴板接口。');
    }
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      return ClipboardContent.fromMap({'text': data?.text});
    } on PlatformException catch (error) {
      throw ClipboardImageException(error.message ?? '系统拒绝读取剪贴板文字。');
    }
  } on PlatformException catch (error) {
    throw ClipboardImageException(error.message ?? '系统拒绝读取剪贴板，请检查粘贴权限。');
  }
}
