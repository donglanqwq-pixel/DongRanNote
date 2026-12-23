import 'dart:io';

import 'package:integration_test/integration_test.dart';

import '../test/reusable_content_shortcuts_test.dart' as reusable;
import '../test/search_chapter_ui_evidence_test.dart' as search;

/// Run only in the designated isolated Android test installation. The host
/// retrieves evidence from this app-private directory after the tests finish.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  if (!Platform.isAndroid) {
    throw UnsupportedError('This entry point requires Android');
  }
  const root =
      '/data/user/0/com.donglan.dongrannote/files/product-verification';
  reusable.registerReusableShortcutTests(
    evidenceRoot: '$root/reusable',
    nativeMobile: true,
  );
  search.registerSearchChapterTests(
    evidenceRoot: '$root/search',
    nativeMobile: true,
  );
}
