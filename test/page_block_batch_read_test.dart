import 'package:idb_shim/idb_client_memory.dart';

import 'support/batch_read_cases.dart';

void main() => runBatchReadCases(newIdbFactoryMemory());
