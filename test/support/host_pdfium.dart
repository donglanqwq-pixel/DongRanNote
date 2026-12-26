import 'dart:io';

import 'package:pdfrx/pdfrx.dart';

/// The test host loads PDFium, even when the widget emulates another platform.
void useHostPdfium() {
  final path = switch (Platform.operatingSystem) {
    'windows' => 'build/native_assets/windows/pdfium.dll',
    'macos' => 'build/native_assets/macos/libpdfium.dylib',
    'linux' => 'build/native_assets/linux/libpdfium.so',
    _ => null,
  };
  if (path == null) return;
  final library = File(path);
  if (library.existsSync()) Pdfrx.pdfiumModulePath = library.absolute.path;
}
