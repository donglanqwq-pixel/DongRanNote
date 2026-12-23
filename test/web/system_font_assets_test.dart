@TestOn('browser')
library;

import 'package:flutter/services.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/text_fonts.dart';
import 'package:flutter/foundation.dart';
import 'package:lightweight_notes/platform/third_party_licenses.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'Web bundle retains all fonts and licenses and registers before text',
    () async {
      final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
      for (final path in [
        ...noteFontAssets.values,
        'assets/fonts/OFL.txt',
        'assets/fonts/OFL-NotoSerifSC.txt',
        'assets/fonts/OFL-NotoSansMono.txt',
      ]) {
        expect(manifest.listAssets(), contains(path));
        expect((await rootBundle.load(path)).lengthInBytes, greaterThan(0));
      }
      await loadWebNoteFonts();
      registerThirdPartyLicenses();
      final licenseNames = <String>{
        await for (final license in LicenseRegistry.licenses)
          ...license.packages,
      };
      expect(
        licenseNames,
        containsAll(['Noto Sans SC', 'Noto Serif SC', 'Noto Sans Mono']),
      );
      expect(noteFontFamily('sans-serif'), noteSansFont);
      expect(noteFontFamily('serif'), noteSerifFont);
      expect(noteFontFamily('monospace'), noteMonoFont);
      expect(noteFontFallback('monospace'), [noteSansFont]);
      double width(String text, String family) {
        final painter = TextPainter(
          text: TextSpan(
            text: text,
            style: noteTextStyle(storedFamily: family, fontSize: 40),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        final result = painter.width;
        painter.dispose();
        return result;
      }

      expect(
        width('iii', 'monospace'),
        closeTo(width('WWW', 'monospace'), .01),
      );
      expect(width('iii', 'sans-serif'), lessThan(width('WWW', 'sans-serif')));
      expect(width('衬线中文', 'serif'), greaterThan(0));
    },
  );
}
