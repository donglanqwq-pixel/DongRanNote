import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/library_models.dart';
import 'package:lightweight_notes/data/page_record_codec.dart';

import 'support/page_record_fixture.dart';

void main() {
  test(
    'browser async reader handles bounded gzip without changing raw bytes',
    () async {
      final raw = encodeJson({'text': '冬闲'});
      expect(await decodePageRecordAsync(raw), {'text': '冬闲'});
      expect(await decodePageRecordAsync(envelope(raw, codec: 0)), {
        'text': '冬闲',
      });
      expect(await decodePageRecordAsync(envelope(raw)), {'text': '冬闲'});
    },
    skip: !kIsWeb,
  );
}
