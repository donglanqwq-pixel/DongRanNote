import 'package:flutter/services.dart';

import 'font_fixtures_web.dart'
    if (dart.library.io) 'font_fixtures_io.dart'
    as fixture;

/// Host tests read source fixtures and register deterministic system-family
/// aliases, never relying on stale production build assets.
/// Web tests exercise the actual Web-only asset bundle.
Future<ByteData> loadFontFixture(String path) => fixture.loadFontFixture(path);

enum FixtureFont {
  sans('NotoSansSC', 'assets/fonts/NotoSansSC-Regular.ttf'),
  lucide(
    'packages/lucide_icons_flutter/Lucide',
    'packages/lucide_icons_flutter/assets/lucide.ttf',
  ),
  genericSans('sans-serif', 'assets/fonts/NotoSansSC-Regular.ttf'),
  material('MaterialIcons', 'fonts/MaterialIcons-Regular.otf');

  const FixtureFont(this.family, this.asset);
  final String family;
  final String asset;
}

Future<void> loadTestFonts([
  List<FixtureFont> fonts = const [FixtureFont.sans, FixtureFont.lucide],
]) async {
  for (final font in fonts) {
    await (FontLoader(
      font.family,
    )..addFont(loadFontFixture(font.asset))).load();
  }
}
