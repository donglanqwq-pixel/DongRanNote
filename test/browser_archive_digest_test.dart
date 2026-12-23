@TestOn('browser')
library;

import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:crypto/crypto.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/archive_digest_web.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:web/web.dart' as web;

void main() {
  test(
    'missing WebCrypto uses chunked digest; rejection fails closed',
    () async {
      final bytes = const SafeArchiveCodec().encode(
        LibrarySnapshot(
          notebooks: [
            Notebook(
              id: 'note',
              title: 'synthetic',
              pages: [
                NotePage(
                  id: 'page',
                  objects: [
                    NoteObject(
                      id: 'text',
                      type: ObjectType.text,
                      text: 'x' * 70000,
                    ),
                  ],
                ),
              ],
            ),
          ],
          folders: [],
          settings: {},
          assets: {},
          assetBytes: {},
        ),
        backup: false,
      );
      expect(web.window.isSecureContext, isTrue);
      final subtle = web.window.crypto.subtle;
      final digest = subtle.getProperty<JSAny?>('digest'.toJS);
      try {
        // Use a dense-manifest-sized offset view, independent of ZIP compression.
        final buffer = Uint8List.fromList(List.generate(131079, (i) => i & 255));
        final view = Uint8List.sublistView(buffer, 7, 131072);
        final expectedDigest = sha256.convert(view).toString();
        expect(await contentDigest(view), expectedDigest);
        subtle.setProperty('digest'.toJS, null);
        expect(await contentDigest(view), expectedDigest);
        expect(startArchiveDigest(Uint8List(70000)), isNull);
        final result = await decodeArchiveAsync(bytes);
        expect(
          result
              .snapshot
              .notebooks
              .single
              .pages
              .single
              .objects
              .single
              .text
              .length,
          70000,
        );

        subtle.setProperty(
          'digest'.toJS,
          ((JSAny? algorithm, JSAny? data) {
            return Future<JSAny?>.error(StateError('synthetic digest failure'))
                .toJS;
          }).toJS,
        );
        await expectLater(contentDigest(view), throwsA(anything));
        await expectLater(
          decodeArchiveAsync(bytes),
          throwsA(
            isA<FormatException>().having(
              (error) => error.message,
              'message',
              contains('无法读取归档'),
            ),
          ),
        );
      } finally {
        subtle.setProperty('digest'.toJS, digest);
      }
    },
  );
}
