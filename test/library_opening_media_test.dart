import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:material_ui/material_ui.dart';

import 'support/editor_navigation.dart';

class _AssetStore extends MemoryKeyValueStore {
  String? watchedKey;
  Completer<void>? gate;
  bool fail = false;
  int reads = 0;

  @override
  Future<Uint8List?> read(String key) async {
    if (key == watchedKey) {
      reads++;
      if (fail) return null;
      await gate?.future;
    }
    return super.read(key);
  }
}

void main() {
  for (final failure in [true, false]) {
    testWidgets(
      failure
          ? 'missing starting-page media still opens the editable note'
          : 'a slow asset cannot block opening past the media budget',
      (tester) async {
        final store = _AssetStore();
        final repo = await LibraryRepository.open(store: store);
        final asset = await repo.putAsset(
          img.encodePng(img.Image(width: 8, height: 8)),
          filename: 'fixture.png',
          mimeType: 'image/png',
        );
        await repo.saveNotebook(
          Notebook(
            id: 'fixture',
            title: 'Opening fixture',
            pages: [
              NotePage(id: 'cover'),
              NotePage(
                id: 'start',
                objects: [
                  NoteObject(
                    id: 'image',
                    type: ObjectType.image,
                    assetId: asset.id,
                  ),
                ],
              ),
            ],
          ),
        );
        await repo.rememberNotebookPage('fixture', 'start');
        store
          ..watchedKey = 'asset/${asset.id}'
          ..fail = failure;
        if (!failure) store.gate = Completer<void>();
        try {
          await tester.pumpWidget(NotesApp(repository: repo));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Opening fixture'));
          await tester.pump();
          if (!failure) {
            expect(store.reads, 1);
            await tester.pump(const Duration(milliseconds: 1950));
            expect(find.byType(EditorScreen), findsNothing);
            await tester.pump(const Duration(milliseconds: 60));
          }
          await tester.pumpAndSettle();
          final screen = tester.widget<EditorScreen>(find.byType(EditorScreen));
          expect(screen.opening!.initialPageId, 'start');
          final media = screen.openingMedia!;
          expect(media.image(asset.id), isNull);
          if (failure) {
            expect(store.reads, greaterThanOrEqualTo(1));
            expect(media.errors.values, contains(contains('fixture.png')));
          } else {
            // The route reuses the request already in flight and displays it
            // once the underlying read resumes.
            store.gate!.complete();
            for (var i = 0; media.image(asset.id) == null && i < 100; i++) {
              await tester.pump();
              await tester.runAsync(
                () => Future<void>.delayed(const Duration(milliseconds: 3)),
              );
            }
            expect(media.image(asset.id), isNotNull);
            expect(store.reads, 1);
          }
          await tapReturnToLibrary(tester);
          await tester.pumpAndSettle();
          expect(find.byType(EditorScreen), findsNothing);
          expect(repo.notebook('fixture')!.pages[1].objects.single.id, 'image');
          expect(tester.takeException(), isNull);
        } finally {
          await tester.pumpWidget(const SizedBox());
          await tester.pumpAndSettle();
          await repo.close();
        }
      },
    );
  }
}
