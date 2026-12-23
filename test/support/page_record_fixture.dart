import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';

// Fixture builder only: production deliberately has no envelope writer.
Uint8List envelope(Uint8List raw, {int codec = 1}) {
  final payload = codec == 0 ? raw : const GZipEncoder().encode(raw);
  final bytes = Uint8List(48 + payload.length);
  bytes.setRange(0, 8, [68, 78, 82, 80, 65, 71, 69, 0]);
  bytes[8] = 1;
  bytes[9] = codec;
  ByteData.sublistView(bytes).setUint32(12, raw.length, Endian.big);
  bytes.setRange(16, 48, sha256.convert(raw).bytes);
  bytes.setRange(48, bytes.length, payload);
  return bytes;
}

