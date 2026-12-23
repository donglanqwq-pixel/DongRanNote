import 'package:flutter/services.dart';
import 'package:pdfrx/pdfrx.dart';

import '../core/text_fonts.dart';

Future<void> registerPdfFonts() async {
  // The PDF worker cannot see the fonts registered with Flutter's FontLoader.
  final font = await rootBundle.load(noteFontAssets[noteSerifFont]!);
  await PdfrxEntryFunctions.instance.addFontData(
    face: 'STSong-Light',
    // The WASM worker takes ownership of the entire transferred buffer.
    data: Uint8List.fromList(Uint8List.sublistView(font)),
    resolvedFace: 'Noto Serif SC',
  );
}
