@TestOn('browser')
library;

import 'dart:js_interop';

import 'package:flutter_test/flutter_test.dart';
import 'package:web/web.dart' as web;

import 'archive_remap_benchmark_test.dart' as bench;

void main() {
  bench.main();
  tearDown(() {
    final all = web.window.performance.getEntriesByType('mark').toDart;
    final marks = [
      for (final mark in all)
        if (mark.name.startsWith('note.import.') ||
            mark.name.startsWith('note.library.'))
          mark,
    ];
    for (final mark in marks) {
      print('TRACE ${mark.startTime.toStringAsFixed(2)} ${mark.name}');
    }
  });
}


