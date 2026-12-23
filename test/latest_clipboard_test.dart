import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/platform/clipboard_content.dart';
import 'package:lightweight_notes/platform/clipboard_owner.dart';
import 'package:lightweight_notes/platform/incoming_file.dart';
import 'package:lightweight_notes/ui/editor_clipboard_access.dart';

void main() {
  late EditorClipboard clipboard;
  var revision = 'system:old';
  var reads = 0;
  String? publishedToken, requestedToken;
  var content = const ClipboardContent();
  Object? readError, writeError;
  Completer<void>? publication;

  EditorClipboardAccess access({
    bool web = false,
    bool nativePublish = false,
    String? writerRevision,
  }) => EditorClipboardAccess(
    web: web,
    nativePublish: nativePublish,
    publishedRevision: (_) => writerRevision,
    readRevision: () async => revision,
    read: ({internalToken}) async {
      reads++;
      requestedToken = internalToken;
      if (readError != null) throw readError!;
      return content;
    },
    publish: ({required token, text, renderPng}) async {
      publishedToken = token;
      if (writeError != null) throw writeError!;
      if (renderPng != null) await renderPng();
      await publication?.future;
    },
  );

  setUp(() {
    clipboard = EditorClipboard()
      ..set([
        NoteObject(
          id: 'editable-original',
          type: ObjectType.text,
          text: 'same',
        ),
      ]);
    revision = 'system:old';
    reads = 0;
    publishedToken = requestedToken = null;
    content = const ClipboardContent();
    readError = writeError = null;
    publication = null;
  });

  test('Windows copy publishes once and preserves editable objects at writer revision', () async {
    final bridge = access(nativePublish: true, writerRevision: revision);
    await bridge.captureCopy(clipboard, text: 'same');
    expect(publishedToken, isNotNull);
    expect((await bridge.latest(clipboard)).objects, true);
    expect(reads, 0);
  });

  test('Windows copy never adopts a later external writer revision', () async {
    final bridge = access(nativePublish: true, writerRevision: 'our-write');
    revision = 'external-write';
    content = const ClipboardContent(text: 'latest external text');
    await bridge.captureCopy(clipboard, text: 'same');
    final latest = await bridge.latest(clipboard);
    expect(latest.objects, false);
    expect(latest.content.text, 'latest external text');
  });

  test('failed Windows publication does not block a later external clipboard generation', () async {
    final bridge = access(nativePublish: true);
    writeError = StateError('write denied');
    await expectLater(
      bridge.captureCopy(clipboard, text: 'same'),
      throwsStateError,
    );
    content = ClipboardContent(text: 'old system content', revision: revision);
    await expectLater(
      bridge.latest(clipboard),
      throwsA(isA<ClipboardImageException>()),
    );
    revision = 'new external generation';
    content = ClipboardContent(
      text: 'new external content',
      revision: revision,
    );
    final latest = await bridge.latest(clipboard);
    expect(latest.objects, false);
    expect(latest.content.text, 'new external content');
  });

  test(
    'unchanged native generation uses editable objects without content read',
    () async {
      final bridge = access();
      await bridge.captureCopy(clipboard);
      expect((await bridge.latest(clipboard)).objects, true);
      expect(reads, 0);
      expect(publishedToken, isNull);
    },
  );

  test(
    'external re-copy of identical text still wins after native version change',
    () async {
      final bridge = access();
      await bridge.captureCopy(clipboard);
      revision = 'system:new';
      content = const ClipboardContent(text: 'same', revision: 'system:new');
      final choice = await bridge.latest(clipboard);
      expect(choice.objects, false);
      expect(choice.content.text, 'same');
      expect(reads, 1);
    },
  );

  test('new system image is not masked by older internal objects', () async {
    final bridge = access();
    await bridge.captureCopy(clipboard);
    revision = 'system:new';
    final image = IncomingFile(
      name: 'copy.png',
      bytes: Uint8List.fromList([1, 2]),
    );
    content = ClipboardContent(image: image, text: 'companion');
    final choice = await bridge.latest(clipboard);
    expect(choice.objects, false);
    expect(choice.content.image, same(image));
    expect(reads, 1);
  });

  test('unsupported reader preserves internal-only copy; permission refusal does not', () async {
    final bridge = access(web: true);
    await bridge.captureCopy(clipboard, text: 'same');
    readError = const ClipboardUnavailableException('unsupported');
    expect((await bridge.latest(clipboard)).objects, true);
    readError = const ClipboardImageException('permission denied');
    await expectLater(
      bridge.latest(clipboard),
      throwsA(isA<ClipboardImageException>()),
    );
  });

  test('Web owns only a real matching clipboard marker', () async {
    final bridge = access(web: true);
    await bridge.captureCopy(clipboard, text: 'same');
    expect(publishedToken, isNotNull);
    content = ClipboardContent(ownerToken: publishedToken, text: 'same');
    expect((await bridge.latest(clipboard)).objects, true);
    expect(requestedToken, publishedToken);
    content = const ClipboardContent(text: 'new system text');
    final choice = await bridge.latest(clipboard);
    expect(choice.objects, false);
    expect(choice.content.text, 'new system text');
  });

  test('copy generation survives another editor access instance', () async {
    await access(web: true).captureCopy(clipboard, text: 'same');
    content = ClipboardContent(ownerToken: publishedToken, text: 'same');
    expect((await access(web: true).latest(clipboard)).objects, true);
  });

  test(
    'owned image must match published pixels as well as the HTML identity',
    () async {
      final bridge = access(web: true);
      final pixels = img.Image(width: 3, height: 2, numChannels: 4)
        ..setPixelRgba(0, 0, 20, 40, 60, 128);
      final original = img.encodePng(pixels, level: 0);
      final reencoded = img.encodePng(pixels, level: 9);
      expect(reencoded, isNot(orderedEquals(original)));
      await bridge.captureCopy(clipboard, renderPng: () async => original);
      content = ClipboardContent(
        ownerToken: publishedToken,
        image: IncomingFile(name: 'own.png', bytes: original),
      );
      expect((await bridge.latest(clipboard)).objects, true);
      content = ClipboardContent(
        ownerToken: publishedToken,
        image: IncomingFile(name: 'reencoded.png', bytes: reencoded),
      );
      expect((await bridge.latest(clipboard)).objects, true);
      content = ClipboardContent(
        ownerToken: 'old-copy-token',
        image: IncomingFile(name: 'old.png', bytes: reencoded),
      );
      expect((await bridge.latest(clipboard)).objects, false);
      content = ClipboardContent(
        ownerToken: publishedToken,
        image: IncomingFile(
          name: 'invalid.png',
          bytes: Uint8List.fromList([1, 2, 3]),
        ),
      );
      expect((await bridge.latest(clipboard)).objects, false);
      pixels.setPixelRgba(0, 0, 21, 40, 60, 128);
      content = ClipboardContent(
        ownerToken: publishedToken,
        image: IncomingFile(name: 'changed.png', bytes: img.encodePng(pixels)),
      );
      expect((await bridge.latest(clipboard)).objects, false);
      content = ClipboardContent(
        ownerToken: publishedToken,
        text: 'new caption',
        image: IncomingFile(name: 'own.png', bytes: original),
      );
      expect((await bridge.latest(clipboard)).objects, false);
      content = ClipboardContent(
        ownerToken: publishedToken,
        text: 'new text without image',
      );
      expect(
        (await bridge.latest(clipboard)).content.text,
        'new text without image',
      );
    },
  );

  test('new image cannot borrow an unchanged text owner marker', () async {
    final bridge = access(web: true);
    await bridge.captureCopy(clipboard, text: 'same');
    content = ClipboardContent(
      ownerToken: publishedToken,
      text: 'same',
      image: IncomingFile(name: 'new.png', bytes: Uint8List.fromList([1])),
    );
    expect((await bridge.latest(clipboard)).objects, false);
  });

  test('changed text cannot reuse a preserved HTML owner marker', () async {
    final bridge = access(web: true);
    await bridge.captureCopy(clipboard, text: 'same');
    content = ClipboardContent(
      ownerToken: publishedToken,
      text: 'edited elsewhere',
    );
    final choice = await bridge.latest(clipboard);
    expect(choice.objects, false);
    expect(choice.content.text, 'edited elsewhere');
  });

  test(
    'replacing or clearing internal contents invalidates old marker',
    () async {
      final bridge = access(web: true);
      await bridge.captureCopy(clipboard, text: 'same');
      final oldRevision = clipboard.revision;
      clipboard.set(clipboard.objects);
      expect(clipboard.revision, greaterThan(oldRevision));
      content = const ClipboardContent(text: 'external');
      expect((await bridge.latest(clipboard)).objects, false);
      expect(requestedToken, isNull);
      clipboard.clear();
      expect((await bridge.latest(clipboard)).content.text, 'external');
    },
  );

  test('pending publication cannot paste stale system data', () async {
    publication = Completer<void>();
    final bridge = access(web: true);
    final copying = bridge.captureCopy(clipboard, text: 'same');
    await expectLater(
      bridge.latest(clipboard),
      throwsA(isA<ClipboardImageException>()),
    );
    expect(reads, 0);
    publication!.complete();
    await copying;
  });

  test(
    'failed publication cannot silently select an older system payload',
    () async {
      writeError = StateError('write denied');
      final bridge = access(web: true);
      await expectLater(
        bridge.captureCopy(clipboard, text: 'same'),
        throwsStateError,
      );
      content = const ClipboardContent(text: 'old external text');
      await expectLater(
        bridge.latest(clipboard),
        throwsA(isA<ClipboardImageException>()),
      );
      content = const ClipboardContent();
      expect((await bridge.latest(clipboard)).objects, true);
    },
  );

  test(
    'empty system clipboard keeps latest still-pasteable internal objects',
    () async {
      final bridge = access();
      await bridge.captureCopy(clipboard);
      revision = 'system:cleared';
      expect((await bridge.latest(clipboard)).objects, true);
      clipboard.clear();
      expect((await bridge.latest(clipboard)).content.isEmpty, true);
    },
  );

  test('ownership HTML escapes content and restricts marker identity', () {
    expect(
      clipboardOwnerHtml('copy_1', text: '<script>\n&'),
      '<div id="${clipboardOwnerPrefix}copy_1">&lt;script&gt;<br>&amp;</div>',
    );
    expect(
      () => clipboardOwnerHtml('" onclick="x', text: 'x'),
      throwsArgumentError,
    );
  });
}
