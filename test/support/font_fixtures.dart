import 'package:flutter/services.dart';

import 'font_fixtures_web.dart'
    if (dart.library.io) 'font_fixtures_io.dart'
    as fixture;

/// Host tests read source fixtures and register deterministic system-family
/// aliases, never relying on stale production build assets.
/// Web tests exercise the actual Web-only asset bundle.
Future<ByteData> loadFontFixture(String path) => fixture.loadFontFixture(path);
