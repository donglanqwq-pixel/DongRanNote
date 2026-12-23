import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show compute, kIsWeb;

import '../platform/page_gzip_stub.dart'
    if (dart.library.js_interop) '../platform/page_gzip_web.dart'
    as web_gzip;
import 'library_models.dart';

class _Envelope {
  const _Envelope(this.codec, this.length, this.payload, this.digest);
  final int codec, length;
  final Uint8List payload, digest;
}

_Envelope? _envelope(Uint8List bytes, int maxDecodedBytes) {
  const magic = [68, 78, 82, 80, 65, 71, 69, 0];
  if (bytes.length < magic.length ||
      !List.generate(
        magic.length,
        (i) => bytes[i] == magic[i],
      ).every((v) => v)) {
    return null;
  }
  if (bytes.length < 48) throw const FormatException('页面封装不完整');
  if (bytes[8] != 1 || bytes[10] != 0 || bytes[11] != 0) {
    throw const FormatException('页面存储版本不受支持');
  }
  final codec = bytes[9];
  if (codec != 0 && codec != 1) throw const FormatException('页面压缩格式不受支持');
  final length = ByteData.sublistView(bytes).getUint32(12, Endian.big);
  if (length == 0 ||
      length > maxDecodedBytes ||
      bytes.length - 48 > maxDecodedBytes) {
    throw const FormatException('页面封装超过安全大小限制');
  }
  return _Envelope(
    codec,
    length,
    Uint8List.sublistView(bytes, 48),
    Uint8List.sublistView(bytes, 16, 48),
  );
}

Map<String, dynamic> _verifyAndDecode(_Envelope envelope, Uint8List decoded) {
  if (decoded.length != envelope.length) {
    throw const FormatException('页面长度校验失败');
  }
  final digest = sha256.convert(decoded).bytes;
  for (var i = 0; i < digest.length; i++) {
    if (digest[i] != envelope.digest[i]) {
      throw const FormatException('页面摘要校验失败');
    }
  }
  return decodeJsonMap(decoded);
}

/// Synchronous compatibility decoder. Web callers must use the async entry for
/// gzip; production writers continue to emit raw JSON and never migrate here.
Map<String, dynamic> decodePageRecord(
  Uint8List bytes, {
  int maxDecodedBytes = 96 * 1024 * 1024,
  bool? allowCompressed,
}) {
  final envelope = _envelope(bytes, maxDecodedBytes);
  if (envelope == null) return decodeJsonMap(bytes);
  if (envelope.codec == 1 && !(allowCompressed ?? !kIsWeb)) {
    throw const FormatException('请使用异步页面读取器解压；原始数据未修改');
  }
  Uint8List decoded;
  try {
    decoded = envelope.codec == 0
        ? envelope.payload
        : const GZipDecoder().decodeBytes(
            envelope.payload,
            verify: true,
            throwOnError: true,
            maxOutputSize: envelope.length,
          );
  } catch (_) {
    throw const FormatException('页面压缩数据损坏或超过声明大小');
  }
  return _verifyAndDecode(envelope, decoded);
}

class _PageDecodeTask {
  const _PageDecodeTask(this.bytes, this.maxDecodedBytes);
  final Uint8List bytes;
  final int maxDecodedBytes;
}

Map<String, dynamic> _decodePageWorker(_PageDecodeTask task) =>
    decodePageRecord(task.bytes, maxDecodedBytes: task.maxDecodedBytes);

Future<Map<String, dynamic>> decodePageRecordAsync(
  Uint8List bytes, {
  int maxDecodedBytes = 96 * 1024 * 1024,
}) async {
  final envelope = _envelope(bytes, maxDecodedBytes);
  if (kIsWeb && envelope?.codec == 1) {
    // Deliberately conservative until Worker-based JSON parsing is validated.
    // Inflation is streaming; final SHA/JSON still have synchronous cost.
    const webLimit = 1024 * 1024;
    if (envelope!.length > webLimit || envelope.payload.length > webLimit) {
      throw const FormatException('网页压缩页面超过1 MiB安全限制，请使用原生应用打开；原始数据未修改');
    }
    final decoded = await web_gzip.inflateWebPage(
      envelope.payload,
      envelope.length,
      webLimit,
    );
    await Future<void>.delayed(Duration.zero);
    return _verifyAndDecode(envelope, decoded);
  }
  if (kIsWeb || (envelope?.codec != 1 && bytes.length < 64 * 1024)) {
    return decodePageRecord(bytes, maxDecodedBytes: maxDecodedBytes);
  }
  return compute(
    _decodePageWorker,
    _PageDecodeTask(Uint8List.fromList(bytes), maxDecodedBytes),
    debugLabel: 'notes.page.decode',
  );
}
