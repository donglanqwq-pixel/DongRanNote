import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';

const noteSansFont = 'NotoSansSC';
const noteSerifFont = 'NotoSerifSC';
const noteMonoFont = 'NotoSansMono';

const noteFontAssets = <String, String>{
  noteSansFont: 'assets/fonts/NotoSansSC-Regular.ttf',
  noteSerifFont: 'assets/fonts/NotoSerifSC-Regular.ttf',
  noteMonoFont: 'assets/fonts/NotoSansMono-Regular.ttf',
};

final Map<String, Future<void>> _webFontRegistrations = {};

/// Register locally bundled Web fonts before the first frame. Native callers
/// use system families and never request these Web-only assets.
Future<void> loadWebNoteFonts() async {
  await Future.wait(
    noteFontAssets.entries.map((entry) {
      return _webFontRegistrations[entry.key] ??= () async {
        try {
          final loader = FontLoader(entry.key)
            ..addFont(rootBundle.load(entry.value));
          await loader.load();
        } catch (_) {
          _webFontRegistrations.remove(entry.key);
          rethrow;
        }
      }();
    }),
  );
}

String noteFontFamily(String stored) {
  final generic = switch (stored) {
    noteSansFont || 'sans-serif' => 'sans-serif',
    noteSerifFont || 'serif' => 'serif',
    noteMonoFont || 'monospace' => 'monospace',
    _ => stored,
  };
  if (!kIsWeb) return generic;
  return switch (generic) {
    'sans-serif' => noteSansFont,
    'serif' => noteSerifFont,
    'monospace' => noteMonoFont,
    _ => stored,
  };
}

String noteFontLabel(String stored) => switch (stored) {
  noteSansFont || 'sans-serif' => '默认',
  noteSerifFont || 'serif' => '衬线',
  noteMonoFont || 'monospace' => '等宽',
  _ => '$stored（可用时）',
};

List<String> noteFontFallback(String stored) {
  final sans = noteFontFamily('sans-serif');
  return noteFontFamily(stored) == sans ? const [] : [sans];
}

TextStyle noteTextStyle({
  required String storedFamily,
  double? fontSize,
  double? height,
  FontWeight? fontWeight,
  Color? color,
}) => TextStyle(
  fontFamily: noteFontFamily(storedFamily),
  fontFamilyFallback: noteFontFallback(storedFamily),
  fontSize: fontSize,
  height: height,
  fontWeight: fontWeight,
  color: color,
);
