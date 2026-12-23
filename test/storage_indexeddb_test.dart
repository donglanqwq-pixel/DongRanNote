import 'package:flutter_test/flutter_test.dart';

import 'support/indexed_db_cases.dart';

void main() {
  for (final scenario in indexedDbRegressionCases) {
    test(scenario.name, scenario.run);
  }
}
