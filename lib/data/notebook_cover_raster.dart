import 'dart:typed_data';

import 'library_models.dart';

/// Versioned derived cover: original paper aspect and only the media it uses.
/// The outer derived cache validates the entry bytes before this is decoded.
class NotebookCoverRaster {
  const NotebookCoverRaster(this.aspectRatio, this.png, this.assetDigests);

  final double aspectRatio;
  final Uint8List png;
  final Map<String, String> assetDigests;

  Uint8List encode() {
    final header = encodeJson({'ratio': aspectRatio, 'assets': assetDigests});
    final bytes = Uint8List(4 + header.length + png.length)
      ..setRange(4, 4 + header.length, header)
      ..setRange(4 + header.length, 4 + header.length + png.length, png);
    ByteData.sublistView(bytes).setUint32(0, header.length);
    return bytes;
  }

  static NotebookCoverRaster? decode(Uint8List bytes) {
    if (bytes.length < 12) return null;
    final length = ByteData.sublistView(bytes).getUint32(0);
    if (length == 0 || length > bytes.length - 12) return null;
    final png = Uint8List.sublistView(bytes, 4 + length);
    const signature = [137, 80, 78, 71, 13, 10, 26, 10];
    for (var i = 0; i < signature.length; i++) {
      if (png[i] != signature[i]) return null;
    }
    try {
      final header = decodeJsonMap(Uint8List.sublistView(bytes, 4, 4 + length));
      final ratio = (header['ratio'] as num).toDouble();
      if (!ratio.isFinite || ratio <= 0) return null;
      return NotebookCoverRaster(
        ratio,
        png,
        Map<String, String>.from(header['assets'] as Map),
      );
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }
}
