import 'dart:io';
import 'dart:isolate';

import 'package:flutter/services.dart';
import 'package:pdfrx/pdfrx.dart';

import 'pdf_math_font.dart';

// These are PDF face names, not Flutter font families. Embedded fonts keep
// their own glyphs and PDFium still uses the document's CID widths.
Future<void> registerPdfFonts() async {
  final List<String> serif;
  final List<String> sans;
  if (Platform.isWindows) {
    final fonts =
        '${Platform.environment['SystemRoot'] ?? r'C:\Windows'}/Fonts';
    // Noto also covers the midline ellipsis (U+22EF) missing in SimSun.
    serif = [
      '$fonts/NotoSerifSC-VF.ttf',
      '$fonts/NotoSerifSC-Regular.ttf',
      '$fonts/simsun.ttc',
      '$fonts/STSONG.TTF',
    ];
    sans = [
      '$fonts/NotoSansSC-VF.ttf',
      '$fonts/Noto Sans SC (TrueType).otf',
      '$fonts/msyh.ttc',
      '$fonts/simhei.ttf',
    ];
  } else if (Platform.isAndroid) {
    serif = [
      '/system/fonts/NotoSerifCJK-Regular.ttc',
      '/system/fonts/NotoSerifCJK-VF.ttc',
    ];
    sans = [
      '/system/fonts/NotoSansCJK-Regular.ttc',
      '/system/fonts/NotoSansCJK-VF.ttc',
      '/system/fonts/DroidSansFallback.ttf',
    ];
  } else if (Platform.isIOS || Platform.isMacOS) {
    serif = [
      '/System/Library/Fonts/Supplemental/Songti.ttc',
      '/System/Library/Fonts/LanguageSupport/Songti.ttc',
    ];
    sans = [
      '/System/Library/Fonts/PingFang.ttc',
      '/System/Library/Fonts/LanguageSupport/PingFang.ttc',
      '/System/Library/Fonts/Core/PingFang.ttc',
    ];
  } else if (Platform.isLinux) {
    serif = ['/usr/share/fonts/opentype/noto/NotoSerifCJK-Regular.ttc'];
    sans = ['/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc'];
  } else {
    return;
  }

  await _register(
    const ['STSong-Light', 'STSongStd-Light', 'STSong', 'SimSun', '宋体'],
    [...serif, ...sans],
  );
  await _register(
    const [
      'STHeiti-Regular',
      'SimHei',
      '黑体',
      'MicrosoftYaHei',
      'Microsoft YaHei',
    ],
    [...sans, ...serif],
  );
  Uint8List? data;
  if (Platform.isWindows) {
    final path = serif.first;
    data = await Isolate.run(() => _mathFace(path));
  } else if (Platform.isAndroid || Platform.isIOS) {
    final paths = await rootBundle.load('assets/fonts/pdf-math-paths.bin');
    final token = Platform.isIOS ? RootIsolateToken.instance : null;
    data = await Isolate.run(
      () => prepareMobilePdfFont(
        [...serif, ...sans],
        Uint8List.sublistView(paths),
        apple: token,
      ),
    );
  }
  if (data != null) {
    await PdfrxEntryFunctions.instance.addFontData(
      face: 'STSong-Light',
      resolvedFace: 'STSongStd-Light',
      data: data,
    );
  }
}

// Runs once on the PDF preparation isolate, never once per page or zoom.
Future<Uint8List?> prepareMobilePdfFont(
  List<String> candidates,
  Uint8List paths, {
  RootIsolateToken? apple,
}) async {
  if (apple != null) {
    BackgroundIsolateBinaryMessenger.ensureInitialized(apple);
    try {
      const channel = MethodChannel('lightweight_notes/pdf_fonts');
      final tables = await channel.invokeMapMethod<String, Uint8List>(
        'chineseTables',
      );
      if (tables != null) {
        final face = _fromTables(tables, paths);
        if (face != null) return face;
      }
    } on PlatformException {
      // Try readable font files on systems without accessible Core Text tables.
    } on MissingPluginException {
      // A host without the iOS plugin can still use system files.
    }
  }
  for (final path in candidates) {
    try {
      final font = File(path);
      if (!font.existsSync()) continue;
      final face = _fromTables(pdfChineseTables(font.readAsBytesSync()), paths);
      if (face != null) return face;
    } on FileSystemException {
      continue;
    } on RangeError {
      continue;
    }
  }
  return null;
}

Uint8List? _fromTables(Map<String, Uint8List> tables, Uint8List paths) {
  try {
    return mobilePdfFace(tables, paths);
  } on FormatException {
    return null;
  } on RangeError {
    return null;
  }
}

Uint8List? _mathFace(String path) {
  final font = File(path);
  final math = File('${font.parent.path}/seguisym.ttf');
  try {
    if (!font.existsSync() || !math.existsSync()) return null;
    return withMathSymbols(font.readAsBytesSync(), math.readAsBytesSync());
  } on FileSystemException {
    return null;
  } on RangeError {
    // A truncated or incompatible font must not block ordinary PDF rendering.
    return null;
  }
}

Future<void> _register(List<String> faces, List<String> paths) async {
  for (final path in paths) {
    try {
      if (!await File(path).exists()) continue;
      for (final face in faces) {
        await PdfrxEntryFunctions.instance.addFontFile(
          face: face,
          filePath: path,
        );
      }
      return;
    } on FileSystemException {
      // A system font can be listed but inaccessible to the app sandbox.
      continue;
    }
  }
}
