import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/platform/external_drop_native.dart';
import 'package:lightweight_notes/platform/external_drop_payload.dart';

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
      onDrop: (_, _) async {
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
  test(
    'mixed drop keeps valid ordered items and reports only rejected items',
    () async {
      final channel = DropTestChannel(binding);
      final drops = <List<ExternalDropPayload>>[];
      final rejections = <String>[];
      final errors = <String>[];
      final receiver = ExternalDropReceiver(
        documents: true,
        accept: (_) => true,
        onBegin: (_) => true,
        onError: errors.add,
        onDrop: (items, rejected) async {
          drops.add(items);
          rejections.addAll(rejected);
        },
      );
      addTearDown(receiver.dispose);
      await Future<void>.delayed(Duration.zero);
      final point = {'x': 12, 'y': 34};
      final png = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
      );
      final pdf = Uint8List.fromList(utf8.encode('%PDF-fixture'));
      expect(await channel.call('dropBegin', point), true);
      expect(
        await channel.call('dropBatch', [
          {...point, 'text': 'first'},
          {
            ...point,
            'bytes': Uint8List.fromList([1, 2, 3]),
            'name': 'bad.png',
          },
          {...point, 'bytes': png, 'name': 'good.png'},
          {...point, 'bytes': pdf, 'name': 'good.pdf', 'document': true},
          {...point, 'text': ''},
          {...point, 'text': 'last'},
        ]),
        true,
      );
      expect(drops, hasLength(1));
      expect(drops.single.map((item) => item.text ?? item.name), [
        'first',
        'good.png',
        'good.pdf',
        'last',
      ]);
      expect(drops.single[1].bytes, png);
      expect(drops.single[2].bytes, pdf);
      expect(
        drops.single.every((item) => item.position == const Offset(12, 34)),
        true,
      );
      expect(errors, isEmpty);
      expect(rejections.join('\n'), contains('仅支持 PNG'));
      expect(rejections.join('\n'), contains('拖入文字为空'));
    },
  );

  test('partial import feedback survives opening the imported item', () async {
    final channel = DropTestChannel(binding);
    final errors = <String>[];
    ExternalDropReceiver? editorReceiver;
    final reasons = <String>[];
    final receiver = ExternalDropReceiver(
      accept: (_) => true,
      onBegin: (_) => true,
      onError: errors.add,
      onDrop: (items, rejected) async {
        reasons.addAll(rejected);
        editorReceiver = ExternalDropReceiver(
          accept: (_) => true,
          onBegin: (_) => true,
          onError: (_) {},
          onDrop: (_, _) async {},
        );
      },
    );
    addTearDown(receiver.dispose);
    addTearDown(() => editorReceiver?.dispose());
    await Future<void>.delayed(Duration.zero);
    final point = {'x': 0, 'y': 0};
    expect(await channel.call('dropBegin', point), true);
    expect(
      await channel.call('dropBatch', [
        {...point, 'text': 'valid'},
        {...point, 'text': ''},
      ]),
      true,
    );
    expect(editorReceiver, isNotNull);
    expect(errors, isEmpty);
    expect(reasons.single, contains('拖入文字为空'));
  });

  test('aggregate limit still rejects the entire native drop', () async {
    final channel = DropTestChannel(binding);
    var drops = 0;
    final errors = <String>[];
    final receiver = ExternalDropReceiver(
      accept: (_) => true,
      onBegin: (_) => true,
      onError: errors.add,
      onDrop: (_, _) async => drops++,
    );
    addTearDown(receiver.dispose);
    await Future<void>.delayed(Duration.zero);
    final point = {'x': 0, 'y': 0};
    expect(await channel.call('dropBegin', point), true);
    expect(
      await channel.call('dropBatch', [
        {...point, 'text': 'valid but batch exceeds budget'},
        {...point, 'bytes': Uint8List(16 * 1024 * 1024)},
        {...point, 'bytes': Uint8List(16 * 1024 * 1024)},
        {...point, 'bytes': Uint8List(1)},
      ]),
      false,
    );
    expect(drops, 0);
    expect(errors.single, contains('32 MiB'));
  });

  test(
    'disposing during image preparation suppresses all later callbacks',
    () async {
      final channel = DropTestChannel(binding);
      var drops = 0;
      final errors = <String>[];
      final receiver = ExternalDropReceiver(
        accept: (_) => true,
        onBegin: (_) => true,
        onError: errors.add,
        onDrop: (_, _) async => drops++,
      );
      addTearDown(receiver.dispose);
      await Future<void>.delayed(Duration.zero);
      final point = {'x': 0, 'y': 0};
      expect(await channel.call('dropBegin', point), true);
      final pending = channel.call('dropBatch', [
        {
          ...point,
          'bytes': base64Decode(
            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
          ),
        },
        {...point, 'text': 'must not import'},
      ]);
      receiver.dispose();
      await pending;
      expect(drops, 0);
      expect(errors, isEmpty);
    },
  );
}
