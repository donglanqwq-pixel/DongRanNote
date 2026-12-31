import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/data/paper_excerpt.dart';

NoteObject _ink(String id, Offset position, {String? group}) => NoteObject(
  id: id,
  type: ObjectType.ink,
  position: position,
  width: 20,
  height: 20,
  groupId: group,
  points: const [
    InkPoint(0, 0, pressure: .3, tilt: .4, time: 1),
    InkPoint(20, 20, pressure: .9, tilt: .8, time: 9),
  ],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('quick placement stacks from the top, manual drops keep their anchor and fit the page', () {
    final sheet = NotePage(id: 'review', width: 400, height: 600);
    const crop = Rect.fromLTWH(20, 30, 250, 100);
    const finger = Offset(200, 220);
    final dropped = excerptLanding(
      crop,
      sheet,
      finger,
      grab: const Offset(10, 20),
    );
    expect(dropped.center, const Offset(190, 200));
    expect(dropped.scale, 1);
    final first = excerptLanding(crop, sheet, finger, arrange: true);
    expect(first.center.dy, 62);
    final prior = sheet.appendObjects([_ink('prior', const Offset(20, 206))]);
    expect(
      excerptLanding(crop, prior, finger, arrange: true).center.dy,
      greaterThan(276),
    );
    const large = Rect.fromLTWH(0, 0, 800, 1100);
    final fit = excerptLanding(large, sheet, const Offset(390, 590));
    expect(fit.scale, lessThan(1));
    expect(fit.center.dx + 400 * fit.scale, lessThanOrEqualTo(sheet.width));
    expect(fit.center.dy + 585 * fit.scale, lessThanOrEqualTo(sheet.height));
  });

  test('crop validation intersects paper and rejects unsafe dimensions', () {
    final page = NotePage(id: 'page', width: 600, height: 800);
    expect(
      paperExcerptRegion(page, const Rect.fromLTRB(-10, -20, 80, 90)),
      const Rect.fromLTRB(0, 0, 80, 90),
    );
    expect(
      () => paperExcerptRegion(page, const Rect.fromLTWH(700, 0, 10, 10)),
      throwsFormatException,
    );
    expect(
      () => paperExcerptRegion(page, Rect.fromLTWH(double.nan, 0, 1, 1)),
      throwsFormatException,
    );
    expect(paperExcerptPixels(const Rect.fromLTWH(20, 30, 100, 80), 3), (
      width: 300,
      height: 240,
    ));
    expect(
      () => paperExcerptPixels(const Rect.fromLTWH(0, 0, 5000, 5000), 3),
      throwsFormatException,
    );
  });

  test('selected original objects preserve vectors and media in one excerpt group with source region', () async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    addTearDown(repo.close);
    final media = MediaService(repo);
    addTearDown(media.dispose);
    final objects = [
      _ink('one', const Offset(10, 20), group: 'original-group'),
      _ink('two', const Offset(40, 20), group: 'original-group'),
      NoteObject(
        id: 'image',
        type: ObjectType.image,
        assetId: 'immutable-original',
        position: const Offset(20, 50),
        width: 50,
        height: 40,
        crop: const Rect.fromLTWH(.1, .2, .7, .6),
      ),
    ];
    final page = NotePage(id: 'source-page', objects: objects);
    final note = Notebook(id: 'source', title: '试题', pages: [page]);
    final before = note.toJson();
    final excerpt = PaperExcerptService(media)
        .selection(note: note, page: page, objects: objects);
    final placed = excerpt.placed(const Offset(240, 360));
    expect(
      placed
          .map((o) => o.id)
          .toSet()
          .intersection(objects.map((o) => o.id).toSet()),
      isEmpty,
    );
    expect(placed[0].points, same(objects[0].points));
    expect(placed.map((object) => object.groupId).toSet(), hasLength(1));
    expect(placed[0].groupId, placed[1].groupId);
    expect(placed[0].groupId, isNot('original-group'));
    expect(placed[2].assetId, 'immutable-original');
    expect(placed[2].crop, objects[2].crop);
    expect(placed.last.text, '试题 · 第 1 页');
    expect(placed.last.link!.noteId, 'source');
    expect(placed.last.link!.pageId, 'source-page');
    expect(placed.last.link!.region, excerpt.region);
    expect(note.toJson(), before);
    final second = excerpt.placed(const Offset(240, 360));
    expect(
      second
          .map((o) => o.id)
          .toSet()
          .intersection(placed.map((o) => o.id).toSet()),
      isEmpty,
    );
  });

  test(
    'destination insertion is one undo and source content remains unchanged',
    () async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final media = MediaService(repo);
      addTearDown(media.dispose);
      final page = NotePage(
        id: 'source-page',
        objects: [_ink('source-ink', const Offset(15, 25))],
      );
      final note = Notebook(id: 'source', title: '笔迹', pages: [page]);
      final target = EditorController(
        Notebook(
          id: 'target',
          title: '工作纸',
          pages: [NotePage(id: 'target-page')],
        ),
      );
      addTearDown(target.dispose);
      final excerpt = PaperExcerptService(media)
          .selection(note: note, page: page, objects: page.objects);
      target.addObjectsToPage(
        'target-page',
        excerpt.placed(const Offset(150, 160)),
        select: true,
        label: '摘录',
      );
      expect(target.page.objects, hasLength(2));
      expect(note.pages.single.objects, hasLength(1));
      target.undo();
      expect(target.page.objects, isEmpty);
      target.redo();
      expect(target.page.objects, hasLength(2));
      final recovered = Notebook.fromJson(target.notebook.toJson());
      expect(recovered.pages.single.objects.last.link!.region, excerpt.region);
    },
  );

  test(
    'local crop retains full ink and rasterizes only crossing content',
    () async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      addTearDown(repo.close);
      final media = MediaService(repo);
      addTearDown(media.dispose);
      final inside = _ink('inside', const Offset(30, 30));
      final crossing = _ink('crossing', const Offset(90, 90));
      final page = NotePage(
        id: 'page',
        width: 200,
        height: 200,
        objects: [
          inside,
          crossing,
          // On light paper this stroke would change color, but it is outside
          // the excerpt and must not turn the in-bounds handwriting into PNG.
          _ink('outside', const Offset(140, 120)).copyWith(color: 0xffffffff),
        ],
      );
      final note = Notebook(id: 'source', title: '局部', pages: [page]);
      final before = note.toJson();
      final excerpt = await PaperExcerptService(media).crop(
        note: note,
        page: page,
        region: const Rect.fromLTWH(10, 10, 90, 90),
        targetBackground: const PageBackground(theme: PaperTheme.light),
        isCurrent: () => true,
      );
      expect(
        excerpt.objects.where((o) => o.type == ObjectType.ink).single.points,
        same(inside.points),
      );
      final rasters = excerpt.objects
          .where((o) => o.type == ObjectType.image)
          .toList();
      expect(rasters, hasLength(2));
      for (final raster in rasters) {
        final bytes = await media.bytes(raster.assetId!);
        final codec = await instantiateImageCodec(bytes);
        final image = (await codec.getNextFrame()).image;
        expect(image.width, 270);
        expect(image.height, 270);
        image.dispose();
        codec.dispose();
      }
      expect(note.toJson(), before);
    },
  );

  test('mismatched paper appearance preserves cropped pixels instead of recoloring vectors', () async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    addTearDown(repo.close);
    final media = MediaService(repo);
    addTearDown(media.dispose);
    final page = NotePage(
      id: 'dark',
      width: 200,
      height: 200,
      background: const PageBackground(theme: PaperTheme.dark),
      objects: [_ink('inside', const Offset(30, 30))],
    );
    final note = Notebook(id: 'source', title: '暗色原稿', pages: [page]);
    final excerpt = await PaperExcerptService(media).crop(
      note: note,
      page: page,
      region: const Rect.fromLTWH(10, 10, 90, 90),
      targetBackground: const PageBackground(),
      isCurrent: () => true,
    );
    expect(excerpt.objects.where((o) => o.type == ObjectType.ink), isEmpty);
    // A fully flattened crop needs one layer, not a separate paper-sized PNG
    // for the background. Check that both the dark sheet and light ink remain.
    final raster = excerpt.objects.singleWhere(
      (o) => o.type == ObjectType.image,
    );
    final codec = await instantiateImageCodec(
      await media.bytes(raster.assetId!),
    );
    addTearDown(codec.dispose);
    final image = (await codec.getNextFrame()).image;
    addTearDown(image.dispose);
    final pixels = (await image.toByteData(format: ImageByteFormat.rawRgba))!;
    expect(pixels.getUint8(0), lessThan(96));
    expect(pixels.getUint8(3), 255);
    final middle = 4 * (90 * image.width + 90);
    expect(pixels.getUint8(middle), greaterThan(pixels.getUint8(0) + 64));
    expect(page.objects.single.points, isNotEmpty);
  });

  test('cancelled crop cannot return an insertable late result', () async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    addTearDown(repo.close);
    final media = MediaService(repo);
    addTearDown(media.dispose);
    final page = NotePage(id: 'page');
    final note = Notebook(id: 'note', title: '取消', pages: [page]);
    await expectLater(
      PaperExcerptService(media).crop(
        note: note,
        page: page,
        region: const Rect.fromLTWH(10, 10, 20, 20),
        isCurrent: () => false,
      ),
      throwsStateError,
    );
    expect(page.objects, isEmpty);
  });
}
