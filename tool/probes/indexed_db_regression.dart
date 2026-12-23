import 'dart:convert';
import 'dart:io';

import '../../test/support/indexed_db_cases.dart';

Future<void> main(List<String> args) async {
  final results = <Map<String, Object?>>[];
  for (final scenario in indexedDbRegressionCases) {
    final clock = Stopwatch()..start();
    try {
      await scenario.run();
      results.add({
        'name': scenario.name,
        'status': 'passed',
        'elapsedMs': clock.elapsedMilliseconds,
      });
      stdout.writeln('PASS ${scenario.name}');
    } catch (error, stack) {
      results.add({
        'name': scenario.name,
        'status': 'failed',
        'error': '$error',
        'stack': '$stack',
      });
      stderr.writeln('FAIL ${scenario.name}: $error');
      exitCode = 1;
    }
  }
  final report = {
    'runtime': Platform.version,
    'backend': 'idb_shim deterministic memory + transaction fault injection; not browser IndexedDB',
    'cases': results,
    'passed': results.where((row) => row['status'] == 'passed').length,
    'total': results.length,
  };
  if (args.length == 2 && args[0] == '--output') {
    final file = File(args[1]);
    await file.parent.create(recursive: true);
    await file.writeAsString(
      '${const JsonEncoder.withIndent('  ').convert(report)}\n',
    );
  } else {
    stdout.writeln(const JsonEncoder.withIndent('  ').convert(report));
  }
}
