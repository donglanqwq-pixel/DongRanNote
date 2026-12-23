import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/platform/external_drop_native.dart';

import 'support/drop_channel.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test('busy, failed, and rejected drops all permit a later import', () async {
    final channel = DropTestChannel(binding);
    final release = Completer<void>();
    var imports = 0;
    final errors = <String>[];
    var accepted = true;
    final receiver = ExternalDropReceiver(
      accept: (_) => accepted,
      onBegin: (_) => true,
      onError: errors.add,
      onDrop: (_) async {
        imports++;
        if (imports == 1) await release.future;
      },
    );
    addTearDown(receiver.dispose);
    await Future<void>.delayed(Duration.zero);
    final position = {'x': 100, 'y': 100};
    expect(await channel.call('dropBegin', position), true);
    final first = channel.call('dropBatch', [
      {...position, 'text': 'first'},
    ]);
    await Future<void>.delayed(Duration.zero);
    expect(await channel.call('dropBegin', position), false);
    release.complete();
    expect(await first, true);
    expect(await channel.call('dropBegin', position), true);
    expect(
      await channel.call('dropBatch', [
        {...position, 'text': ''},
      ]),
      false,
    );
    expect(errors, hasLength(1));
    accepted = false;
    expect(await channel.call('dropBegin', position), false);
    accepted = true;
    expect(await channel.call('dropBegin', position), true);
    expect(
      await channel.call('dropBatch', [
        {...position, 'text': 'next'},
      ]),
      true,
    );
    expect(imports, 2);
  });
}
