import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:web/web.dart' as web;
import 'package:lightweight_notes/platform/clipboard_web.dart';
import 'package:lightweight_notes/platform/clipboard_owner.dart';
import 'package:lightweight_notes/platform/clipboard_write_web.dart';
import 'package:lightweight_notes/platform/incoming_file.dart';

@JS('Object.getOwnPropertyDescriptor')
external JSObject? _descriptor(JSObject target, JSString key);
@JS('Object.defineProperty')
external JSObject _define(JSObject target, JSString key, JSObject descriptor);
@JS('Reflect.deleteProperty')
external bool _delete(JSObject target, JSString key);

web.Blob _text(String value, [String type = 'text/plain']) =>
    web.Blob([value.toJS].toJS, web.BlobPropertyBag(type: type));
web.Blob _image(Uint8List value) =>
    web.Blob([value.toJS].toJS, web.BlobPropertyBag(type: 'image/png'));
web.ClipboardItem _item(Map<String, web.Blob> values) {
  final object = JSObject();
  for (final entry in values.entries) {
    object.setProperty(entry.key.toJS, entry.value);
  }
  return web.ClipboardItem(object);
}

void main() {
  const channel = MethodChannel('clipboard-test-unused');
  late JSObject? original;
  late JSObject fake;
  var items = <web.ClipboardItem>[];
  var reads = 0, writes = 0, textReads = 0;
  Object? readError, writeError;
  final pixels = img.Image(width: 3, height: 2, numChannels: 4)
    ..setPixelRgba(0, 0, 20, 40, 60, 128);
  final png = img.encodePng(pixels, level: 0);
  setUp(() {
    items = [];
    reads = writes = textReads = 0;
    readError = writeError = null;
    original = _descriptor(web.window.navigator, 'clipboard'.toJS);
    fake = JSObject();
    fake.setProperty(
      'read'.toJS,
      (() {
        reads++;
        return (readError == null
                ? Future.value(items.toJS)
                : Future<JSArray<web.ClipboardItem>>.error(readError!))
            .toJS;
      }).toJS,
    );
    fake.setProperty(
      'readText'.toJS,
      (() {
        textReads++;
        return Future.value('plain-only'.toJS).toJS;
      }).toJS,
    );
    fake.setProperty(
      'write'.toJS,
      ((JSArray<web.ClipboardItem> value) {
        writes++;
        return (() async {
          if (writeError != null) throw writeError!;
          // Real ClipboardItem resolves its native Blob/Promise representations;
          // this fake never calls the OS clipboard or overwrites user contents.
          final snapshot = value.toDart;
          for (final item in snapshot) {
            for (final type in item.types.toDart) {
              await item.getType(type.toDart).toDart;
            }
          }
          items = snapshot;
          return null as JSAny?;
        })().toJS;
      }).toJS,
    );
    _define(
      web.window.navigator,
      'clipboard'.toJS,
      JSObject()
        ..setProperty('configurable'.toJS, true.toJS)
        ..setProperty('value'.toJS, fake),
    );
  });
  tearDown(() {
    if (original == null) {
      _delete(web.window.navigator, 'clipboard'.toJS);
    } else {
      _define(web.window.navigator, 'clipboard'.toJS, original!);
    }
  });

  test(
    'one read returns plain text without probing unavailable image format',
    () async {
      items = [
        _item({'text/plain': _text('系统文字')}),
      ];
      final value = await readClipboardContent(channel);
      expect(value.text, '系统文字');
      expect(value.image, isNull);
      expect(reads, 1);
      expect(textReads, 0);
    },
  );

  test(
    'image representation wins over companion URL and keeps bytes',
    () async {
      items = [
        _item({
          'image/png': _image(png),
          'text/plain': _text('https://host/image.png'),
        }),
      ];
      final value = await readClipboardContent(channel);
      expect(value.image!.bytes, png);
      expect(value.text, isNull);
      expect(reads, 1);
      expect(textReads, 0);
    },
  );

  test('text copy writes synchronously and owner survives ClipboardItem round trip', () async {
    final pending = publishClipboardSelection(
      token: 'copy_1',
      text: 'a < b\n中文',
    );
    expect(writes, 1);
    expect(reads, 0);
    await pending;
    final plain = await items.single.getType('text/plain').toDart;
    expect((await plain.text().toDart).toDart, 'a < b\n中文');
    final value = await readClipboardContent(channel, internalToken: 'copy_1');
    expect(value.ownerToken, 'copy_1');
    expect(value.text, 'a < b\n中文');
  });

  test('image write starts before deferred rendering and publishes interoperable PNG', () async {
    final render = Completer<Uint8List>();
    var renderCalls = 0;
    final pending = publishClipboardSelection(
      token: 'image_1',
      renderPng: () {
        renderCalls++;
        return render.future;
      },
    );
    expect(writes, 1);
    expect(renderCalls, 0);
    await Future<void>.delayed(Duration.zero);
    expect(renderCalls, 1);
    render.complete(png);
    await pending;
    expect(items.single.types.toDart.map((v) => v.toDart), [
      'image/png',
      'text/html',
    ]);
    final image = await items.single.getType('image/png').toDart;
    expect((await image.arrayBuffer().toDart).toDart.asUint8List(), png);
    expect(
      (await readClipboardContent(
        channel,
        internalToken: 'image_1',
      )).ownerToken,
      'image_1',
    );
    expect(reads, 1);
  });

  test(
    'unreadable ownership HTML keeps this generation image or text',
    () async {
      for (final image in [true, false]) {
        final value = image ? _image(png) : _text('new system text');
        final type = image ? 'image/png' : 'text/plain';
        final item = _item({
          'text/html': _text('unreadable', 'text/html'),
          type: value,
        });
        _define(
          item,
          'getType'.toJS,
          JSObject()
            ..setProperty('configurable'.toJS, true.toJS)
            ..setProperty(
              'value'.toJS,
              ((JSString requested) {
                return (requested.toDart == 'text/html'
                        ? Future<web.Blob>.error(
                            web.DOMException(
                              'representation unavailable',
                              'NotFoundError',
                            ),
                          )
                        : Future.value(value))
                    .toJS;
              }).toJS,
            ),
        );
        items = [item];
        final content = await readClipboardContent(
          channel,
          internalToken: 'old_copy',
        );
        expect(content.ownerToken, isNull);
        if (image) {
          expect(content.image!.bytes, png);
        } else {
          expect(content.text, 'new system text');
        }
      }
      expect(reads, 2);
      expect(textReads, 0);
    },
  );

  test('foreign marker never selects older internal objects', () async {
    items = [
      _item({
        'text/html': _text(
          clipboardOwnerHtml('other_copy', text: 'new'),
          'text/html',
        ),
        'text/plain': _text('new'),
      }),
    ];
    final value = await readClipboardContent(
      channel,
      internalToken: 'old_copy',
    );
    expect(value.ownerToken, isNull);
    expect(value.text, 'new');
  });

  test('matching header with modified HTML is not an owned image', () async {
    final html =
        '<div id="${clipboardOwnerPrefix}copy_1"><img src="data:image/png;base64,${'x' * 500000}"></div>';
    items = [
      _item({'text/html': _text(html, 'text/html'), 'image/png': _image(png)}),
    ];
    final value = await readClipboardContent(channel, internalToken: 'copy_1');
    expect(value.ownerToken, isNull);
    expect(value.image!.bytes, png);
    expect(
      web.document.querySelector('#${clipboardOwnerPrefix}copy_1'),
      isNull,
    );
  });

  test(
    'browser PNG re-encoding keeps owner but stale marker does not',
    () async {
      final reencoded = img.encodePng(pixels, level: 9);
      expect(reencoded, isNot(orderedEquals(png)));
      items = [
        _item({
          'text/html': _text(
            clipboardOwnerHtml('copy_1', png: png),
            'text/html',
          ),
          'image/png': _image(reencoded),
        }),
      ];
      final value = await readClipboardContent(
        channel,
        internalToken: 'copy_1',
      );
      expect(value.ownerToken, 'copy_1');
      expect(value.image!.bytes, reencoded);
      expect(
        (await readClipboardContent(
          channel,
          internalToken: 'old_copy',
        )).ownerToken,
        isNull,
      );
    },
  );

  test('invalid or oversized PNG headers remain system images', () async {
    final oversized = Uint8List.fromList(png);
    ByteData.sublistView(oversized).setUint32(16, 2049);
    for (final invalid in [
      Uint8List.fromList([1, 2, 3]),
      oversized,
    ]) {
      items = [
        _item({
          'text/html': _text(
            clipboardOwnerHtml('copy_1', png: invalid),
            'text/html',
          ),
          'image/png': _image(invalid),
        }),
      ];
      final value = await readClipboardContent(
        channel,
        internalToken: 'copy_1',
      );
      expect(value.ownerToken, isNull);
      expect(value.image!.bytes, invalid);
    }
  });

  test('external rich-editor image and caption changes do not inherit ownership', () async {
    final changedPixels = pixels.clone()..setPixelRgba(0, 0, 21, 40, 60, 128);
    final changed = img.encodePng(changedPixels);
    for (final html in [
      clipboardOwnerHtml('copy_1', png: changed),
      clipboardOwnerHtml(
        'copy_1',
        png: png,
      ).replaceFirst('</div>', 'new caption</div>'),
      clipboardOwnerHtml('copy_1', text: 'now text'),
    ]) {
      items = [
        _item({
          'text/html': _text(html, 'text/html'),
          'image/png': _image(png),
        }),
      ];
      final value = await readClipboardContent(
        channel,
        internalToken: 'copy_1',
      );
      expect(value.ownerToken, isNull);
      expect(value.image!.bytes, png);
    }
    items = [
      _item({
        'text/html': _text(
          clipboardOwnerHtml('copy_1', png: changed),
          'text/html',
        ),
        'image/png': _image(changed),
      }),
    ];
    final value = await readClipboardContent(channel, internalToken: 'copy_1');
    // Reader confirms the current representations agree; the helper must still
    // compare against the image actually published for this copy generation.
    expect(value.ownerToken, 'copy_1');
    expect(value.image!.bytes, changed);
  });

  test(
    'permission denial remains explicit and never triggers second read',
    () async {
      readError = web.DOMException('denied', 'NotAllowedError');
      await expectLater(
        readClipboardContent(channel),
        throwsA(isA<ClipboardImageException>()),
      );
      expect(reads, 1);
      expect(textReads, 0);
    },
  );

  test(
    'text-only reader still works when image read API is unavailable',
    () async {
      _delete(fake, 'read'.toJS);
      expect((await readClipboardContent(channel)).text, 'plain-only');
      expect(textReads, 1);
      expect(reads, 0);
      await expectLater(
        readClipboardImage(channel),
        throwsA(isA<ClipboardImageException>()),
      );
    },
  );

  test('clipboard revision probe never reads user content', () async {
    expect(await readClipboardRevision(channel), isNull);
    expect(reads, 0);
    expect(textReads, 0);
  });

  test('write denial does not initiate a clipboard read', () async {
    writeError = web.DOMException('denied', 'NotAllowedError');
    await expectLater(
      publishClipboardSelection(token: 'copy_1', text: 'own'),
      throwsA(isA<ClipboardImageException>()),
    );
    expect(writes, 1);
    expect(reads, 0);
  });

  test(
    'renderer rejection is reported once without unhandled MIME promises',
    () async {
      final unhandled = <JSAny?>[];
      final listener = ((web.Event event) {
        event.preventDefault();
        unhandled.add((event as web.PromiseRejectionEvent).reason);
      }).toJS;
      web.window.addEventListener('unhandledrejection', listener);
      addTearDown(
        () => web.window.removeEventListener('unhandledrejection', listener),
      );
      for (final renderer in <Future<Uint8List> Function()>[
        () async => throw StateError('render failed'),
        () async => Uint8List(0),
        () async => Uint8List(16 * 1024 * 1024 + 1),
      ]) {
        await expectLater(
          publishClipboardSelection(token: 'failure_1', renderPng: renderer),
          throwsA(isA<ClipboardImageException>()),
        );
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(unhandled, isEmpty);
      }
      writeError = web.DOMException('denied', 'NotAllowedError');
      final render = Completer<Uint8List>();
      await expectLater(
        publishClipboardSelection(
          token: 'failure_2',
          renderPng: () => render.future,
        ),
        throwsA(isA<ClipboardImageException>()),
      );
      await Future<void>.delayed(Duration.zero);
      render.completeError(StateError('late render failed'));
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(unhandled, isEmpty);
      expect(reads, 0);
    },
  );
}
