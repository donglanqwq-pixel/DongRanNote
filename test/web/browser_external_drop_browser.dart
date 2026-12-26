import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/platform/external_drop.dart';
import 'package:web/web.dart' as web;

void main() {
  final drops = <List<ExternalDropPayload>>[];
  final rejections = <List<String>>[];
  final errors = <String>[];
  var begins = 0;
  var acceptAll = true;
  var beginOk = true;
  late ExternalDropReceiver receiver;

  setUp(() {
    drops.clear();
    rejections.clear();
    errors.clear();
    begins = 0;
    acceptAll = true;
    beginOk = true;
    receiver = ExternalDropReceiver(
      accept: (_) => acceptAll,
      onBegin: (_) {
        begins++;
        return beginOk;
      },
      onDrop: (values, rejected) async {
        drops.add(values);
        rejections.add(rejected);
      },
      onError: errors.add,
    );
  });

  tearDown(() => receiver.dispose());

  Future<void> waitFor(bool Function() done) async {
    for (var i = 0; i < 500; i++) {
      if (done()) return;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    fail('condition was not reached');
  }

  Uint8List png() => base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
  );

  web.File pngFile([String name = 'image.png', Uint8List? bytes]) {
    final data = bytes ?? png();
    return web.File(
      <JSAny>[data.toJS].toJS,
      name,
      web.FilePropertyBag(type: 'image/png'),
    );
  }

  web.DragEvent fire(String type, web.DataTransfer? data) {
    final event = web.DragEvent(
      type,
      web.DragEventInit(
        clientX: 10,
        clientY: 10,
        dataTransfer: data,
        bubbles: true,
        cancelable: true,
      ),
    );
    (web.document.body ?? web.document).dispatchEvent(event);
    return event;
  }

  test('capture prevents navigation despite stopPropagation', () async {
    final stopper = ((web.Event event) {
      event.stopPropagation();
    }).toJS;
    final body = web.document.body!;
    body.addEventListener('dragover', stopper);
    body.addEventListener('drop', stopper);
    addTearDown(() {
      body.removeEventListener('dragover', stopper);
      body.removeEventListener('drop', stopper);
    });
    final transfer = web.DataTransfer()..setData('text/plain', 'hello');
    expect(fire('dragover', transfer).defaultPrevented, true);
    expect(fire('drop', transfer).defaultPrevented, true);
    await waitFor(() => drops.isNotEmpty);
    expect(drops, hasLength(1));
    expect(drops.single, hasLength(1));
    expect(drops.single.single.text, 'hello');
    expect(errors, isEmpty);
  });

  test('internal note drag and empty offers are not swallowed', () async {
    final internal = web.DataTransfer()
      ..setData('application/x-dongrannote-internal-note', 'note-id');
    expect(fire('dragover', internal).defaultPrevented, false);
    expect(fire('drop', internal).defaultPrevented, false);
    expect(fire('drop', null).defaultPrevented, false);
    final empty = web.DataTransfer();
    expect(fire('drop', empty).defaultPrevented, false);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(begins, 0);
    expect(drops, isEmpty);
    expect(errors, isEmpty);
  });

  test('rejected location cancels navigation without importing', () async {
    acceptAll = false;
    final transfer = web.DataTransfer();
    transfer.items.add(pngFile());
    expect(fire('drop', transfer).defaultPrevented, true);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(begins, 0);
    expect(drops, isEmpty);
    expect(errors, isEmpty);
  });

  test('onBegin rejection reports once without importing', () async {
    beginOk = false;
    final transfer = web.DataTransfer()..setData('text/plain', 'hello');
    expect(fire('drop', transfer).defaultPrevented, true);
    await waitFor(() => errors.isNotEmpty);
    expect(errors.single, '未找到可放置的位置');
    expect(drops, isEmpty);
  });

  test('real files become one atomic image batch', () async {
    final transfer = web.DataTransfer();
    transfer.items.add(pngFile('a.png'));
    transfer.items.add(pngFile('b.png'));
    expect(fire('drop', transfer).defaultPrevented, true);
    await waitFor(() => drops.isNotEmpty);
    expect(drops, hasLength(1));
    expect(drops.single, hasLength(2));
    for (final payload in drops.single) {
      expect(payload.bytes, isNotNull);
      expect(ExternalDropPayload.imageExtension(payload.bytes!), 'png');
      expect(payload.text, isNull);
    }
    expect(errors, isEmpty);
  });

  test(
    'library accepts mixed documents and ignores unsupported files',
    () async {
      receiver.dispose();
      receiver = ExternalDropReceiver(
        documents: true,
        accept: (_) => true,
        onBegin: (_) {
          begins++;
          return true;
        },
        onDrop: (values, rejected) async {
          drops.add(values);
          rejections.add(rejected);
        },
        onError: errors.add,
      );
      web.File file(String name, String value) => web.File(
        <JSAny>[Uint8List.fromList(utf8.encode(value)).toJS].toJS,
        name,
      );
      final transfer = web.DataTransfer();
      transfer.items.add(file('ignore.zip', 'do not import'));
      transfer.items.add(file('线代.DLNOTE', 'note archive bytes'));
      transfer.items.add(file('notes.pdf', '%PDF-example'));
      transfer.items.add(file('注释.txt', '冬日笔记'));
      transfer.items.add(pngFile('图示.png'));
      transfer.setData('text/plain', '附加批注');
      expect(fire('drop', transfer).defaultPrevented, true);
      await waitFor(() => drops.isNotEmpty);
      expect(drops.single.map((value) => value.name), [
        '线代.DLNOTE',
        'notes.pdf',
        '注释.txt',
        '图示.png',
        null,
      ]);
      expect(drops.single.take(2).every((value) => value.document), isTrue);
      expect(drops.single[2].text, '冬日笔记');
      expect(drops.single[3].bytes, png());
      expect(drops.single[4].text, '附加批注');
      expect(errors, isEmpty);
    },
  );

  test(
    'unsupported files and ordinary links neither import nor navigate',
    () async {
      final transfer = web.DataTransfer();
      transfer.items.add(
        web.File(<JSAny>['not portable'.toJS].toJS, 'archive.zip'),
      );
      expect(fire('drop', transfer).defaultPrevented, true);
      final link = web.DataTransfer()
        ..setData('text/uri-list', 'https://example.test/document')
        ..setData('text/plain', 'https://example.test/document');
      expect(fire('drop', link).defaultPrevented, true);
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(begins, 0);
      expect(drops, isEmpty);
      expect(errors, isEmpty);
    },
  );

  test(
    'image files do not also import their HTML or URL representation',
    () async {
      for (final (type, value) in [
        ('text/html', '<img src="https://example.test/image.png">'),
        ('text/uri-list', 'https://example.test/image.png'),
      ]) {
        drops.clear();
        rejections.clear();
        final transfer = web.DataTransfer()
          ..setData(type, value)
          ..setData('text/plain', 'https://example.test/image.png');
        transfer.items.add(pngFile());
        expect(fire('drop', transfer).defaultPrevented, true);
        await waitFor(() => drops.isNotEmpty);
        expect(drops.single.single.bytes, png());
        expect(drops.single.single.text, isNull);
      }
      expect(errors, isEmpty);
    },
  );

  test('accompanying text counts toward the batch limit', () async {
    final transfer = web.DataTransfer()..setData('text/plain', '附加批注');
    for (var i = 0; i < 8; i++) {
      transfer.items.add(pngFile('$i.png'));
    }
    expect(fire('drop', transfer).defaultPrevented, true);
    await waitFor(() => errors.isNotEmpty);
    expect(drops, isEmpty);
  });

  test('file items are used when the files list is empty', () async {
    final transfer = web.DataTransfer();
    transfer.items.add(pngFile());
    final emptyFiles = web.DataTransfer().files;
    _overrideProperty(transfer, 'files', emptyFiles);
    expect(fire('drop', transfer).defaultPrevented, true);
    await waitFor(() => drops.isNotEmpty);
    expect(drops, hasLength(1));
    expect(drops.single, hasLength(1));
    expect(
      ExternalDropPayload.imageExtension(drops.single.single.bytes!),
      'png',
    );
    expect(errors, isEmpty);
  });

  test('web page image uses data src and ignores companion URL', () async {
    final source = 'data:image/png;base64,${base64Encode(png())}';
    final transfer = web.DataTransfer()
      ..setData('text/html', '<img src="$source" alt="pic">')
      ..setData('text/plain', 'https://example.com/pic.png');
    expect(fire('drop', transfer).defaultPrevented, true);
    await waitFor(() => drops.isNotEmpty);
    expect(drops.single.single.bytes, isNotNull);
    expect(drops.single.single.text, isNull);
    expect(errors, isEmpty);
  });

  test('web page image rejects file and script sources', () async {
    for (final source in ['file:///tmp/pic.png', 'javascript:alert(1)']) {
      errors.clear();
      final transfer = web.DataTransfer()
        ..setData('text/html', '<img src="$source">');
      expect(fire('drop', transfer).defaultPrevented, true);
      await waitFor(() => errors.isNotEmpty);
      expect(errors.single, '仅支持 http/https 或 data 图片地址');
      expect(drops, isEmpty);
    }
  });

  test('relative image src requires a uri-list context', () async {
    final transfer = web.DataTransfer()
      ..setData('text/html', '<img src="pic.png">');
    expect(fire('drop', transfer).defaultPrevented, true);
    await waitFor(() => errors.isNotEmpty);
    expect(errors.single, '图片地址不完整');
    expect(drops, isEmpty);
  });

  test('relative image src uses uri-list resource URL verbatim', () async {
    final original = png();
    final harness = installFetch((url, init) {
      final stream = ControlledStream()..enqueue(original);
      stream.close();
      return imageResponse(stream);
    });
    final transfer = web.DataTransfer()
      ..setData('text/uri-list', 'https://host/a/img.jpg\n')
      ..setData(
        'text/html',
        '<base href="https://ignored.test/x/"><img src="../img.jpg">',
      );
    expect(fire('drop', transfer).defaultPrevented, true);
    await waitFor(() => drops.isNotEmpty);
    // The source document already resolved the relative src; resolving it a
    // second time against the uri-list would produce https://host/img.jpg.
    expect(harness.urls.single, 'https://host/a/img.jpg');
    expect(drops.single.single.bytes, original);
    expect(errors, isEmpty);
  });

  test('single relative image rejects an extra uri-list link', () async {
    final harness = installFetch((url, init) {
      final stream = ControlledStream()..enqueue(png());
      stream.close();
      return imageResponse(stream);
    });
    final transfer = web.DataTransfer()
      ..setData(
        'text/uri-list',
        'https://host/a/img.jpg\nhttps://host/a/other-link\n',
      )
      ..setData('text/html', '<img src="../img.jpg">');
    expect(fire('drop', transfer).defaultPrevented, true);
    await waitFor(() => errors.isNotEmpty);
    expect(errors.single, '图片地址不完整');
    expect(harness.requests, isEmpty);
    expect(drops, isEmpty);
  });

  test('two relative images map in uri-list order', () async {
    final harness = installFetch((url, init) {
      final stream = ControlledStream()..enqueue(png());
      stream.close();
      return imageResponse(stream);
    });
    final transfer = web.DataTransfer()
      ..setData(
        'text/uri-list',
        'https://host/a/first.jpg\nhttps://host/a/second.jpg\n',
      )
      ..setData('text/html', '<img src="first.jpg"><img src="second.jpg">');
    expect(fire('drop', transfer).defaultPrevented, true);
    await waitFor(() => drops.isNotEmpty);
    expect(harness.urls, [
      'https://host/a/first.jpg',
      'https://host/a/second.jpg',
    ]);
    expect(drops.single, hasLength(2));
    expect(errors, isEmpty);
  });

  for (final absoluteFirst in [true, false]) {
    test(
      'mixed image sources map with absolute anchors first=$absoluteFirst',
      () async {
        final original = png();
        final harness = installFetch((url, init) {
          final stream = ControlledStream()..enqueue(original);
          stream.close();
          return imageResponse(stream);
        });
        const absolute = 'https://host/a/fixed.png';
        const relativeResource = 'https://host/a/img.jpg';
        final ordered = absoluteFirst
            ? [absolute, relativeResource]
            : [relativeResource, absolute];
        final markup = absoluteFirst
            ? '<img src="$absolute"><img src="../img.jpg">'
            : '<img src="../img.jpg"><img src="$absolute">';
        final transfer = web.DataTransfer()
          ..setData('text/uri-list', ordered.join('\n'))
          ..setData('text/html', markup);
        expect(fire('drop', transfer).defaultPrevented, true);
        await waitFor(() => drops.isNotEmpty);
        expect(harness.urls, ordered);
        expect(drops.single, hasLength(2));
        for (final payload in drops.single) {
          expect(payload.bytes, original);
        }
        expect(errors, isEmpty);
      },
    );
  }

  test(
    'mixed image sources reject mismatched absolute anchor before fetch',
    () async {
      final harness = installFetch((url, init) {
        final stream = ControlledStream()..enqueue(png());
        stream.close();
        return imageResponse(stream);
      });
      final transfer = web.DataTransfer()
        ..setData(
          'text/uri-list',
          'https://host/a/not-fixed.png\nhttps://host/a/img.jpg',
        )
        ..setData(
          'text/html',
          '<img src="https://host/a/fixed.png"><img src="../img.jpg">',
        );
      expect(fire('drop', transfer).defaultPrevented, true);
      await waitFor(() => errors.isNotEmpty);
      expect(errors.single, '图片地址不完整');
      expect(harness.requests, isEmpty);
      expect(drops, isEmpty);
    },
  );

  test('two relative images reject a single ambiguous uri', () async {
    final harness = installFetch((url, init) {
      final stream = ControlledStream()..enqueue(png());
      stream.close();
      return imageResponse(stream);
    });
    final transfer = web.DataTransfer()
      ..setData('text/uri-list', 'https://host/a/only.jpg\n')
      ..setData('text/html', '<img src="first.jpg"><img src="second.jpg">');
    expect(fire('drop', transfer).defaultPrevented, true);
    await waitFor(() => errors.isNotEmpty);
    expect(errors.single, '图片地址不完整');
    expect(harness.requests, isEmpty);
    expect(drops, isEmpty);
  });

  test('remote image streams exact bytes and omits credentials', () async {
    final original = png();
    final harness = installFetch((url, init) {
      final stream = ControlledStream();
      stream.enqueue(original.sublist(0, 10));
      stream.enqueue(original.sublist(10));
      stream.close();
      return imageResponse(stream);
    });
    final transfer = web.DataTransfer()
      ..setData('text/html', '<img src="http://example.test/pic.png">');
    expect(fire('drop', transfer).defaultPrevented, true);
    await waitFor(() => drops.isNotEmpty);
    expect(drops.single.single.bytes, original);
    expect(harness.requests.single.credentials, 'omit');
    expect(harness.urls.single, 'http://example.test/pic.png');
    expect(errors, isEmpty);
    // Success removes the controller: dispose must not abort it afterwards.
    receiver.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(harness.signals.single.aborted, false);
  });

  test('header rejection aborts and releases each request', () async {
    for (final scenario in ['length', 'mime', 'http']) {
      drops.clear();
      rejections.clear();
      errors.clear();
      final harness = installFetch((url, init) {
        final stream = ControlledStream();
        return switch (scenario) {
          'length' => imageResponse(
            stream,
            contentLength: ExternalDropPayload.maxImageBytes + 1,
          ),
          'mime' => imageResponse(stream, contentType: 'text/html'),
          _ => imageResponse(stream, status: 500),
        };
      });
      final transfer = web.DataTransfer()
        ..setData('text/html', '<img src="http://example.test/$scenario.png">');
      expect(fire('drop', transfer).defaultPrevented, true, reason: scenario);
      await waitFor(() => errors.isNotEmpty);
      expect(harness.signals.single.aborted, true, reason: scenario);
      expect(drops, isEmpty, reason: scenario);
    }
  });

  test('streaming overflow aborts and cancels without dropping', () async {
    late ControlledStream stream;
    final harness = installFetch((url, init) {
      stream = ControlledStream();
      stream.enqueue(Uint8List(9 * 1024 * 1024));
      stream.enqueue(Uint8List(8 * 1024 * 1024));
      return imageResponse(stream);
    });
    final transfer = web.DataTransfer()
      ..setData('text/html', '<img src="http://example.test/big.png">');
    expect(fire('drop', transfer).defaultPrevented, true);
    await waitFor(() => errors.isNotEmpty);
    expect(errors.single, '拖入图片为空或超过 16 MiB');
    expect(harness.signals.single.aborted, true);
    expect(stream.cancelled, true);
    expect(drops, isEmpty);
  });

  test('dispose aborts a pending remote read without late callbacks', () async {
    late ControlledStream stream;
    web.AbortSignal? signal;
    installFetch((url, init) {
      stream = ControlledStream();
      signal = init.signal;
      init.signal.addEventListener(
        'abort',
        ((web.Event event) => stream.error()).toJS,
      );
      return imageResponse(stream);
    });
    final transfer = web.DataTransfer()
      ..setData('text/html', '<img src="http://example.test/slow.png">');
    expect(fire('drop', transfer).defaultPrevented, true);
    await waitFor(() => signal != null);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    receiver.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(signal!.aborted, true);
    expect(drops, isEmpty);
    expect(errors, isEmpty);
  });

  test('duplicate image sources stay distinct and count first', () async {
    final harness = installFetch((url, init) {
      final stream = ControlledStream()..enqueue(png());
      stream.close();
      return imageResponse(stream);
    });
    var transfer = web.DataTransfer()
      ..setData(
        'text/html',
        '<img src="http://example.test/a.png">'
            '<img src="http://example.test/a.png">',
      );
    expect(fire('drop', transfer).defaultPrevented, true);
    await waitFor(() => drops.isNotEmpty);
    expect(drops.single, hasLength(2));
    expect(harness.requests, hasLength(2));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    drops.clear();
    rejections.clear();
    errors.clear();
    final before = harness.requests.length;
    transfer = web.DataTransfer()
      ..setData(
        'text/html',
        List.filled(9, '<img src="http://example.test/a.png">').join(),
      );
    expect(fire('drop', transfer).defaultPrevented, true);
    await waitFor(() => errors.isNotEmpty);
    expect(errors.single, '每次最多拖入 8 张图片');
    expect(harness.requests.length, before);
    expect(drops, isEmpty);
  });

  test('item count limit is checked before reading', () async {
    final transfer = web.DataTransfer();
    for (var i = 0; i < 9; i++) {
      transfer.items.add(pngFile('$i.png'));
    }
    fire('drop', transfer);
    await waitFor(() => errors.isNotEmpty);
    expect(errors.single, '每次最多拖入 8 张图片或文字');
    expect(drops, isEmpty);
  });

  test('single image size limit is checked before reading', () async {
    final transfer = web.DataTransfer();
    transfer.items.add(pngFile('big.png', Uint8List(16 * 1024 * 1024 + 1)));
    fire('drop', transfer);
    await waitFor(() => errors.isNotEmpty);
    expect(errors.single, '拖入图片为空或超过 16 MiB');
    expect(drops, isEmpty);
  });

  test('batch size limit is checked before reading', () async {
    final transfer = web.DataTransfer();
    transfer.items.add(pngFile('a.png', Uint8List(16 * 1024 * 1024)));
    transfer.items.add(pngFile('b.png', Uint8List(16 * 1024 * 1024)));
    transfer.items.add(pngFile('c.png', Uint8List(1)));
    fire('drop', transfer);
    await waitFor(() => errors.isNotEmpty);
    expect(errors.single, '每批拖入内容不能超过 32 MiB');
    expect(drops, isEmpty);
  });

  test(
    'a lone invalid image reports failure without an empty import',
    () async {
      final transfer = web.DataTransfer();
      transfer.items.add(pngFile('bad.png', Uint8List.fromList([1, 2, 3])));
      fire('drop', transfer);
      await waitFor(() => errors.isNotEmpty);
      expect(errors.single, '仅支持 PNG、JPEG、WebP 和 BMP 图片');
      expect(drops, isEmpty);
    },
  );

  test(
    'mixed bad files preserve valid bytes, text, order and one delivery',
    () async {
      final transfer = web.DataTransfer();
      transfer.items.add(pngFile('first.png'));
      transfer.items.add(pngFile('bad.png', Uint8List.fromList([1, 2, 3])));
      transfer.items.add(
        web.File(
          <JSAny>[
            Uint8List.fromList([255]).toJS,
          ].toJS,
          'bad.txt',
        ),
      );
      transfer.items.add(pngFile('empty.png', Uint8List(0)));
      transfer.items.add(pngFile('last.png'));
      transfer.setData('text/plain', 'valid accompanying text');
      fire('drop', transfer);
      await waitFor(() => drops.isNotEmpty);
      expect(drops, hasLength(1));
      expect(drops.single.map((item) => item.name), [
        'first.png',
        'last.png',
        null,
      ]);
      expect(drops.single[0].bytes, png());
      expect(drops.single[1].bytes, png());
      expect(drops.single[2].text, 'valid accompanying text');
      expect(errors, isEmpty);
      expect(rejections.single.join('\n'), contains('仅支持 PNG'));
      expect(rejections.single.join('\n'), contains('拖入图片为空'));
    },
  );

  test(
    'a failed remote image releases its request and preserves the next image',
    () async {
      final harness = installFetch((url, init) {
        final stream = ControlledStream();
        if (url.endsWith('bad.png')) return imageResponse(stream, status: 500);
        stream.enqueue(png());
        stream.close();
        return imageResponse(stream);
      });
      final transfer = web.DataTransfer()
        ..setData(
          'text/html',
          '<img src="https://example.test/bad.png"><img src="https://example.test/good.png">',
        );
      fire('drop', transfer);
      await waitFor(() => drops.isNotEmpty);
      expect(harness.requests, hasLength(2));
      expect(harness.signals.first.aborted, true);
      expect(drops, hasLength(1));
      expect(drops.single.single.bytes, png());
      expect(errors, isEmpty);
      expect(rejections.single.single, '图片请求失败（HTTP 500）');
    },
  );

  test('dispose removes listeners and suppresses callbacks', () async {
    receiver.dispose();
    final transfer = web.DataTransfer()..setData('text/plain', 'hello');
    expect(fire('drop', transfer).defaultPrevented, false);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(begins, 0);
    expect(drops, isEmpty);
    expect(errors, isEmpty);
  });

  test('dispose during file read drops the batch silently', () async {
    final transfer = web.DataTransfer();
    transfer.items.add(pngFile());
    fire('drop', transfer);
    receiver.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(drops, isEmpty);
    expect(errors, isEmpty);
  });

  test('a second drop while busy reports once', () async {
    final first = web.DataTransfer();
    first.items.add(pngFile());
    fire('drop', first);
    final second = web.DataTransfer()..setData('text/plain', 'later');
    fire('drop', second);
    await waitFor(() => drops.isNotEmpty);
    expect(drops, hasLength(1));
    expect(errors, ['正在导入，请稍后再拖入']);
  });

  test('plain text keeps the existing text path', () async {
    final transfer = web.DataTransfer()..setData('text/plain', 'hello\n冬冉');
    expect(fire('drop', transfer).defaultPrevented, true);
    await waitFor(() => drops.isNotEmpty);
    expect(drops.single.single.text, 'hello\n冬冉');
    expect(drops.single.single.bytes, isNull);
    expect(errors, isEmpty);
  });
}

@JS('Object.defineProperty')
external void _defineProperty(
  JSObject target,
  JSString key,
  JSObject descriptor,
);

void _overrideProperty(JSObject target, String key, JSObject value) {
  final descriptor = JSObject()
    ..setProperty('value'.toJS, value)
    ..setProperty('configurable'.toJS, true.toJS);
  _defineProperty(target, key.toJS, descriptor);
}

class FetchRecord {
  FetchRecord(this.url, this.credentials, this.signal);

  final String url;
  final String? credentials;
  final web.AbortSignal signal;
}

class FetchHarness {
  final urls = <String>[];
  final requests = <FetchRecord>[];
  final signals = <web.AbortSignal>[];
}

/// Replace window.fetch for one test and restore it afterwards. The handler
/// receives the requested URL and the recorded init values, and returns a real
/// Response so the transport exercises its normal streaming path.
FetchHarness installFetch(
  web.Response Function(String url, FetchRecord init) handler,
) {
  final harness = FetchHarness();
  final original = globalContext.getProperty<JSAny?>('fetch'.toJS);
  globalContext.setProperty(
    'fetch'.toJS,
    ((JSString url, JSAny? init) {
      final urlText = url.toDart;
      final initObject = init! as JSObject;
      final credentials = initObject
          .getProperty<JSString?>('credentials'.toJS)
          ?.toDart;
      final signal = initObject.getProperty<JSAny?>('signal'.toJS)!;
      final record = FetchRecord(
        urlText,
        credentials,
        signal as web.AbortSignal,
      );
      harness.urls.add(urlText);
      harness.requests.add(record);
      harness.signals.add(record.signal);
      // fetch must return a Promise; the transport awaits it with .toDart.
      return Future.value(handler(urlText, record)).toJS;
    }).toJS,
  );
  addTearDown(() {
    globalContext.setProperty('fetch'.toJS, original);
  });
  return harness;
}

/// A ReadableStream whose chunks are enqueued from Dart, so remote reads can be
/// held open, completed, or failed on demand.
class ControlledStream {
  ControlledStream() {
    final source = JSObject();
    source.setProperty(
      'start'.toJS,
      ((JSAny? controller) {
        _controller = controller! as web.ReadableStreamDefaultController;
      }).toJS,
    );
    source.setProperty(
      'cancel'.toJS,
      ((JSAny? reason) {
        cancelled = true;
      }).toJS,
    );
    stream = web.ReadableStream(source);
  }

  late final web.ReadableStream stream;
  web.ReadableStreamDefaultController? _controller;
  bool cancelled = false;

  void enqueue(Uint8List bytes) => _controller!.enqueue(bytes.toJS);
  void close() => _controller!.close();
  void error() => _controller!.error();
}

web.Response imageResponse(
  ControlledStream stream, {
  int status = 200,
  String contentType = 'image/png',
  int? contentLength,
}) {
  final headers = web.Headers();
  headers.set('content-type', contentType);
  if (contentLength != null) headers.set('content-length', '$contentLength');
  return web.Response(
    stream.stream,
    web.ResponseInit(status: status, headers: headers),
  );
}
