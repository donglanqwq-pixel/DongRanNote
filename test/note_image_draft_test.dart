import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/paper_space.dart';
import 'package:lightweight_notes/data/export_service.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/note_image_draft.dart';

Uint8List _png(int width, int height) {
  final image = img.Image(width: width, height: height, numChannels: 4);
  img.fill(image, color: img.ColorRgba8(20, 80, 210, 255));
  image.setPixelRgba(0, 0, 0, 0, 0, 0);
  image.setPixelRgba(width - 1, height - 1, 240, 60, 10, 255);
  return Uint8List.fromList(img.encodePng(image));
}

NoteObject _mark(String id) => NoteObject(
  id: id,
  type: ObjectType.shape,
  position: const ui.Offset(2, 2),
  width: 6,
  height: 6,
  color: 0xffff0000,
  fillColor: 0xffff0000,
  strokeWidth: 0,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final size in [(64, 48), (65, 49), (1, 1)]) {
    test(
      'draft preserves ${size.$1} × ${size.$2} pixels and full crop',
      () async {
        final source = _png(size.$1, size.$2);
        final draft = await NoteImageDraft.open(source);
        addTearDown(draft.close);
        final page = draft.notebook.pages.single;
        expect(page.width, size.$1);
        expect(page.height, size.$2);
        expect(page.background.kind, BackgroundKind.image);
        expect(page.background.color, 0);
        expect(page.background.crop, const ui.Rect.fromLTWH(0, 0, 1, 1));
        expect(page.automaticBlank, isFalse);
        expect(page.objects, isEmpty);
        expect(
          await draft.repository.readAsset(page.background.assetId!),
          source,
        );
        final output = img.decodePng(
          await draft.png(page, active: () => true),
        )!;
        expect((output.width, output.height), size);
        final corner = output.getPixel(size.$1 - 1, size.$2 - 1);
        expect([corner.r, corner.g, corner.b, corner.a], [240, 60, 10, 255]);
        if (size.$1 > 1) expect(output.getPixel(0, 0).a, 0);
        expect(draft.repository.catalogEntries, hasLength(1));
      },
    );
  }

  test(
    'composite contains edits and owns the original receive bytes',
    () async {
      final source = _png(65, 49);
      final original = Uint8List.fromList(source);
      final draft = await NoteImageDraft.open(source);
      addTearDown(draft.close);
      source.fillRange(0, source.length, 0);
      final page = draft.notebook.pages.single.appendObjects([_mark('edit')]);
      final output = img.decodePng(await draft.png(page, active: () => true))!;
      expect(output.getPixel(5, 5).r, 255);
      expect(output.getPixel(5, 5).g, 0);
      expect(output.getPixel(30, 20).b, 210);
      expect(
        await draft.repository.readAsset(page.background.assetId!),
        original,
      );
      expect(draft.notebook.pages.single.objects, isEmpty);
    },
  );

  test('only explicit save creates independent editable copies and survives reopen', () async {
    final store = MemoryKeyValueStore();
    final destination = await LibraryRepository.open(store: store);
    final existing = await destination.createNotebook('原笔记');
    final before = jsonEncode(existing.toJson());
    final draft = await NoteImageDraft.open(_png(65, 49));
    final edited = draft.notebook.withPage(
      0,
      draft.notebook.pages.single.appendObjects([_mark('edit')]),
    );
    await draft.png(edited.pages.single, active: () => true);
    expect(destination.catalogEntries.map((e) => e.id), [existing.id]);
    for (var i = 0; i < 2; i++) {
      await draft.saveCopy(
        edited,
        destination,
        expectedRestoreEpoch: destination.restoreEpoch,
      );
    }
    expect(destination.catalogEntries, hasLength(3));
    expect(jsonEncode(destination.notebook(existing.id)!.toJson()), before);
    final copies = destination.catalogEntries
        .where((e) => e.id != existing.id)
        .map((e) => destination.notebook(e.id)!)
        .toList();
    expect(copies.map((e) => e.id).toSet(), hasLength(2));
    for (final copy in copies) {
      expect(copy.id, isNot(edited.id));
      expect(copy.pages.single.id, isNot(edited.pages.single.id));
      expect(copy.pages.single.objects.single.id, isNot('edit'));
      expect(copy.pages.single.objects.single.fillColor, 0xffff0000);
    }
    await draft.close();
    await destination.close();
    final reopened = await LibraryRepository.open(store: store);
    addTearDown(reopened.close);
    expect(reopened.catalogEntries, hasLength(3));
    expect(jsonEncode(reopened.notebook(existing.id)!.toJson()), before);
    for (final copy in copies) {
      final page = reopened.notebook(copy.id)!.pages.single;
      final output = img.decodePng(
        await renderRelayPage(reopened, page, active: () => true),
      )!;
      expect(output.getPixel(10, 10).r, 255);
      expect(output.getPixel(10, 10).g, 0);
      expect(await reopened.readAsset(page.background.assetId!), _png(65, 49));
    }
  });

  test(
    'discard and cancellation leave the original library untouched',
    () async {
      final store = MemoryKeyValueStore();
      final destination = await LibraryRepository.open(store: store);
      final original = await destination.createNotebook('保留');
      final records = {
        for (final e in store.records.entries)
          e.key: Uint8List.fromList(e.value),
      };
      final draft = await NoteImageDraft.open(_png(65, 49));
      await expectLater(
        draft.png(draft.notebook.pages.single, active: () => false),
        throwsA(isA<ThumbnailRenderCancelled>()),
      );
      await draft.close();
      await draft.close();
      expect(
        () => draft.png(draft.notebook.pages.single, active: () => true),
        throwsStateError,
      );
      expect(store.records, records);
      await destination.close();
      final reopened = await LibraryRepository.open(store: store);
      addTearDown(reopened.close);
      expect(reopened.catalogEntries.single.id, original.id);
    },
  );

  test(
    'save rejects an old restore epoch without adding assets or notes',
    () async {
      final destination = await LibraryRepository.open(
        store: MemoryKeyValueStore(),
      );
      addTearDown(destination.close);
      await destination.createNotebook('保留');
      final epoch = destination.restoreEpoch;
      await destination.restoreBackup(
        await destination.exportBackup(),
        replace: true,
      );
      final store = destination.store as MemoryKeyValueStore;
      final before = store.commitCount;
      final draft = await NoteImageDraft.open(_png(65, 49));
      addTearDown(draft.close);
      await expectLater(
        draft.saveCopy(
          draft.notebook,
          destination,
          expectedRestoreEpoch: epoch,
        ),
        throwsStateError,
      );
      expect(store.commitCount, before);
      expect(destination.catalogEntries, hasLength(1));
    },
  );

  test('failed import preserves destination and allows retry', () async {
    final store = MemoryKeyValueStore();
    final destination = await LibraryRepository.open(store: store);
    addTearDown(destination.close);
    await destination.createNotebook('保留');
    final before = {
      for (final e in store.records.entries) e.key: Uint8List.fromList(e.value),
    };
    final draft = await NoteImageDraft.open(_png(65, 49));
    addTearDown(draft.close);
    store.failNextCommit = true;
    await expectLater(
      draft.saveCopy(
        draft.notebook,
        destination,
        expectedRestoreEpoch: destination.restoreEpoch,
      ),
      throwsStateError,
    );
    expect(store.records, before);
    expect(destination.catalogEntries, hasLength(1));
    await draft.saveCopy(
      draft.notebook,
      destination,
      expectedRestoreEpoch: destination.restoreEpoch,
    );
    expect(destination.catalogEntries, hasLength(2));
  });

  test(
    'rejects wrong type, damaged PNG, byte limit and oversized header',
    () async {
      final corrupt = Uint8List.fromList(_png(65, 49).take(40).toList());
      final huge = _png(1, 1);
      ByteData.sublistView(huge).setUint32(16, 8193);
      for (final input in [
        Uint8List(0),
        Uint8List.fromList(img.encodeJpg(img.Image(width: 4, height: 4))),
        corrupt,
        Uint8List(32 * 1024 * 1024 + 1),
        huge,
      ]) {
        await expectLater(NoteImageDraft.open(input), throwsFormatException);
      }
    },
  );

  test(
    'selected page retains folds and omits inactive paper without modifying it',
    () async {
      final repository = await LibraryRepository.open(
        store: MemoryKeyValueStore(),
      );
      addTearDown(repository.close);
      final page = NotePage(
        id: 'selected',
        width: 60,
        height: 100,
        background: const PageBackground(color: 0xffeeeeee),
        objects: [_mark('inactive')],
      ).addFace().insertFold(50, 40);
      final before = jsonEncode(page.toJson());
      final output = img.decodePng(
        await renderRelayPage(repository, page, active: () => true),
      )!;
      expect((output.width, output.height), (120, 280));
      expect(output.getPixel(10, 10).r, 238);
      expect(output.getPixel(10, 10).g, 238);
      expect(jsonEncode(page.toJson()), before);
      await expectLater(
        renderRelayPage(repository, page, active: () => false),
        throwsA(isA<ThumbnailRenderCancelled>()),
      );
    },
  );
}
