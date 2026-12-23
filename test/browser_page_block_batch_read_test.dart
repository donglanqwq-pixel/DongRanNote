@TestOn('browser')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:idb_shim/idb_browser.dart';

import 'support/batch_read_cases.dart';

void main() => runBatchReadCases(idbFactoryBrowser);
