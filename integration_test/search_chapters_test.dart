import 'package:integration_test/integration_test.dart';

import '../test/search_chapter_ui_evidence_test.dart' as search;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  search.registerSearchChapterTests(
    evidenceRoot: 'artifacts/reports/verification/product-native/search',
    nativeDesktop: true,
  );
}
