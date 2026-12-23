import 'package:integration_test/integration_test.dart';

import '../test/reusable_content_shortcuts_test.dart' as reusable;

/// Reuses the accepted interaction paths in the real Windows runner. Native
/// evidence stays separate from the wider host-test matrix and uses OS fonts.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  reusable.registerReusableShortcutTests(
    evidenceRoot: 'artifacts/reports/verification/product-native/reusable',
    nativeDesktop: true,
  );
}
