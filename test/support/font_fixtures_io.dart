import 'dart:io';

import 'package:flutter/services.dart';

const _genericAliases = {
  'assets/fonts/NotoSansSC-Regular.ttf': 'sans-serif',
  'assets/fonts/NotoSerifSC-Regular.ttf': 'serif',
  'assets/fonts/NotoSansMono-Regular.ttf': 'monospace',
};
final Map<String, Future<ByteData>> _fixtures = {};

Future<ByteData> loadFontFixture(String path) {
  if (!path.startsWith('assets/fonts/')) return rootBundle.load(path);
  return _fixtures[path] ??= _readAndRegister(path);
}

Future<ByteData> _readAndRegister(String path) async {
  try {
    final data = ByteData.sublistView(await File(path).readAsBytes());
    final alias = _genericAliases[path];
    if (alias != null) {
      // FlutterTester has no guaranteed system CJK fonts. This host-test-only
      // alias makes production generic-family styles render deterministic glyphs.
      await (FontLoader(alias)..addFont(Future.value(data))).load();
    }
    return data;
  } catch (_) {
    _fixtures.remove(path);
    rethrow;
  }
}
