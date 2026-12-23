import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../core/brand_watermark.dart';

bool _registered = false;

/// The Flutter wrapper supplies its own MIT notice. Register the upstream
/// Lucide ISC and inherited Feather MIT notices separately and offline.
void registerThirdPartyLicenses() {
  if (_registered) return;
  _registered = true;
  LicenseRegistry.addLicense(() async* {
    yield const LicenseEntryWithLineBreaks([
      'DongRanNote fixed brand glyph artwork',
    ], brandWatermarkLicense);
  });
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks(
      const ['Lucide icons (1.70.0)', 'Feather-derived icons'],
      await rootBundle.loadString('assets/licenses/lucide-1.70.0-LICENSE.txt'),
    );
  });
  if (!kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.windows ||
          defaultTargetPlatform == TargetPlatform.android)) {
    LicenseRegistry.addLicense(() async* {
      for (final entry in const {
        'curl': 'curl-COPYING',
        'dtl': 'dtl-COPYING',
        'Mbed TLS framework': 'mbedtls-framework-LICENSE',
        'Mbed TLS': 'mbedtls-LICENSE',
        'SQLite': 'sqlite-README.md',
        'TF-PSA-Crypto': 'tf-psa-crypto-LICENSE',
        'yyjson': 'yyjson-LICENSE',
      }.entries) {
        yield LicenseEntryWithLineBreaks(
          ['GlobalSend SDK: ${entry.key}'],
          await rootBundle.loadString(
            'third_party/globalsend_sdk/licenses/${entry.value}',
          ),
        );
      }
    });
  }
  if (!kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS)) {
    LicenseRegistry.addLicense(() async* {
      yield LicenseEntryWithLineBreaks(
        const ['DejaVu Sans 2.35 (PDF math outlines)'],
        await rootBundle.loadString('assets/licenses/DejaVu-LICENSE.txt'),
      );
    });
  }
  if (kIsWeb) {
    LicenseRegistry.addLicense(() async* {
      for (final font in const {
        'Noto Sans SC': 'assets/fonts/OFL.txt',
        'Noto Serif SC': 'assets/fonts/OFL-NotoSerifSC.txt',
        'Noto Sans Mono': 'assets/fonts/OFL-NotoSansMono.txt',
      }.entries) {
        yield LicenseEntryWithLineBreaks([
          font.key,
        ], await rootBundle.loadString(font.value));
      }
    });
  }
}
