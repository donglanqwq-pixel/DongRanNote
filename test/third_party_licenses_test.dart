import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/platform/third_party_licenses.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'upstream Lucide and Feather notices are bundled and registered once',
    () async {
      final source = await rootBundle.loadString(
        'assets/licenses/lucide-1.70.0-LICENSE.txt',
      );
      expect(source, contains('ISC License'));
      expect(source, contains('Lucide Icons and Contributors'));
      expect(source, contains('The MIT License (MIT)'));
      expect(source, contains('Cole Bemis'));
      registerThirdPartyLicenses();
      registerThirdPartyLicenses();
      final licenses = await LicenseRegistry.licenses
          .where((entry) => entry.packages.contains('Lucide icons (1.70.0)'))
          .toList();
      expect(licenses, hasLength(1));
      expect(licenses.single.packages, contains('Feather-derived icons'));
      final displayed = licenses.single.paragraphs
          .map((p) => p.text)
          .join('\n');
      expect(displayed, contains('Permission to use, copy, modify'));
      expect(displayed, contains('Cole Bemis'));
    },
  );
}
