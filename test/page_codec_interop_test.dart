// Unexecuted Dart consumer of independently generated synthetic Python fixtures.
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/page_record_codec.dart';

void main() {
  final corpus = jsonDecode(File('test/fixtures/page_codec_interop.json').readAsStringSync()) as Map<String, dynamic>;
  for (final raw in corpus['cases'] as List) {
    final item = raw as Map<String, dynamic>;
    test('Python wire fixture ${item['name']}', () {
      final bytes = base64Decode(item['base64'] as String);
      if (item['accept'] == true) {
        expect(decodePageRecord(bytes), corpus['logical']);
      } else {
        expect(() => decodePageRecord(bytes), throwsFormatException);
      }
    });
  }
}
