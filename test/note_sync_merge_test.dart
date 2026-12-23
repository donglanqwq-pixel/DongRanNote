import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_models.dart';
import 'package:lightweight_notes/data/note_sync_merge.dart';
import 'package:lightweight_notes/data/note_sync_projection.dart';

final _time = DateTime.utc(2026, 1, 1);

Notebook note(
  List<NotePage> pages, {
  String title = '笔记',
  List<NoteChapter> chapters = const [],
}) => Notebook(
  id: 'note',
  title: title,
  pages: pages,
  chapters: chapters,
  createdAt: _time,
  updatedAt: _time,
);
NoteObject ink(String id, [double x = 1]) => NoteObject(
  id: id,
  type: ObjectType.ink,
  points: [InkPoint(x, 2, pressure: .7, time: 19)],
);
NotePage page(String id, List<NoteObject> objects) =>
    NotePage(id: id, objects: objects);
NoteSyncProjection projection(
  Notebook note, {
  Map<String, Uint8List> images = const {},
  List<NoteFolder> folders = const [],
}) => NoteSyncProjection.fromSnapshot(
  LibrarySnapshot(
    notebooks: [note],
    folders: folders,
    settings: {},
    assets: {
      for (final e in images.entries)
        e.key: AssetRecord(
          id: e.key,
          filename: '${e.key}.png',
          mimeType: 'image/png',
          size: e.value.length,
          sha256: sha256.convert(e.value).toString(),
        ),
    },
    assetBytes: images,
  ),
);
Notebook resolved(
  NoteMergePlan plan, [
  Map<String, NoteMergeChoice> choices = const {},
]) => plan.resolve(choices).toSnapshot().notebooks.single;
Map<String, NoteMergeChoice> select(
  NoteMergePlan plan,
  NoteMergeChoice choice,
) => {for (final conflict in plan.conflicts) conflict.key: choice};

void main() {
  test('creation timestamps alone do not require a merge decision', () {
    final initial = note([page('p', [])]);
    final local = initial.copyWith(
      createdAt: _time.add(const Duration(hours: 2)),
    );
    final remote = initial.copyWith(
      createdAt: _time.add(const Duration(hours: 1)),
    );
    final plan = NoteMergePlan(
      local: projection(local),
      remote: projection(remote),
      base: projection(initial),
    );
    expect(plan.conflicts, isEmpty);
    expect(resolved(plan).createdAt, remote.createdAt);
  });

  test(
    'both text edits occupy separate pages, never overlapping text boxes',
    () {
      final original = NoteObject(
        id: 'text',
        type: ObjectType.text,
        text: '原文',
      );
      final b = note([
        page('p', [original]),
      ]);
      final plan = NoteMergePlan(
        local: projection(
          b.copyWith(
            pages: [
              page('p', [original.copyWith(text: '本机文字')]),
            ],
          ),
        ),
        remote: projection(
          b.copyWith(
            pages: [
              page('p', [original.copyWith(text: '对方文字')]),
            ],
          ),
        ),
        base: projection(b),
      );
      expect(plan.conflicts.single.localSummary, '本机文字');
      expect(plan.conflicts.single.remoteSummary, '对方文字');
      final result = resolved(plan, select(plan, NoteMergeChoice.both));
      expect(result.pages, hasLength(2));
      expect(result.pages.first.objects.single.text, '本机文字');
      expect(result.pages.last.objects.single.text, '对方文字');
      expect(
        result.pages.map((p) => p.objects.single.id).toSet(),
        hasLength(2),
      );
    },
  );

  test('preview asset reader returns immutable original bytes', () {
    final bytes = Uint8List.fromList([9, 8, 7]);
    final object = NoteObject(
      id: 'img',
      type: ObjectType.image,
      assetId: 'asset',
    );
    final p = projection(
      note([
        page('p', [object]),
      ]),
      images: {'asset': bytes},
    );
    final plan = NoteMergePlan(local: p, remote: p, base: p);
    expect(plan.readAsset('asset'), bytes);
    expect(plan.readAsset('missing'), isNull);
    expect(() => plan.readAsset('asset')![0] = 3, throwsUnsupportedError);
  });

  test('independent ink and metadata edits merge without changing inputs', () {
    final b = note([
      page('p', [ink('original')]),
    ]);
    final l = b.copyWith(
      title: '本机名称',
      pages: [
        page('p', [ink('original'), ink('local')]),
      ],
    );
    final r = b.copyWith(
      favorite: true,
      pages: [
        page('p', [ink('original'), ink('remote')]),
      ],
    );
    final local = projection(l), remote = projection(r);
    final plan = NoteMergePlan(
      local: local,
      remote: remote,
      base: projection(b),
    );
    expect(plan.conflicts, isEmpty);
    final result = resolved(plan);
    expect(result.title, '本机名称');
    expect(result.favorite, isTrue);
    expect(result.pages.single.objects.map((o) => o.id).toSet(), {
      'original',
      'local',
      'remote',
    });
    expect(
      result.pages.single.objects.first.points.single.toJson(),
      ink('original').points.single.toJson(),
    );
    expect(local.toSnapshot().notebooks.single.toJson(), l.toJson());
    expect(remote.toSnapshot().notebooks.single.toJson(), r.toJson());
  });

  test(
    'same object edits require choice and both remaps editable identities',
    () {
      final b = note([
        page('p', [ink('same')]),
      ]);
      NoteObject edit(double x) =>
          ink('same', x).copyWith(groupId: 'g', crossPageId: 'c');
      final plan = NoteMergePlan(
        local: projection(
          b.copyWith(
            pages: [
              page('p', [edit(3), ink('local')]),
            ],
          ),
        ),
        remote: projection(
          b.copyWith(
            pages: [
              page('p', [edit(4), ink('remote')]),
            ],
          ),
        ),
        base: projection(b),
      );
      expect(plan.conflicts.single.key, 'object/same');
      expect(plan.conflicts.single.localPage, isNotNull);
      expect(() => plan.resolve({}), throwsStateError);
      final result = resolved(plan, {'object/same': NoteMergeChoice.both});
      expect(result.pages, hasLength(2));
      expect(result.pages.first.objects, hasLength(3));
      expect(result.pages.last.objects, hasLength(3));
      final objects = result.pages.expand((p) => p.objects).toList();
      expect(objects.map((o) => o.id).toSet(), hasLength(6));
      final copy = objects.singleWhere((o) => o.points.single.x == 4);
      expect(copy.id, isNot('same'));
      expect(copy.groupId, isNot('g'));
      expect(copy.crossPageId, isNot('c'));
      expect(objects.map((o) => o.points.single.x), containsAll([3, 4]));
    },
  );

  test(
    'delete versus edit is explicit and does not lose independent local ink',
    () {
      final b = note([
        page('p', [ink('same')]),
      ]);
      final plan = NoteMergePlan(
        local: projection(
          b.copyWith(
            pages: [
              page('p', [ink('local')]),
            ],
          ),
        ),
        remote: projection(
          b.copyWith(
            pages: [
              page('p', [ink('same', 8)]),
            ],
          ),
        ),
        base: projection(b),
      );
      expect(plan.conflicts.single.localSummary, '已删除');
      expect(plan.conflicts.single.allowBoth, isFalse);
      expect(
        resolved(
          plan,
          select(plan, NoteMergeChoice.remote),
        ).pages.single.objects.map((o) => o.id),
        containsAll(['local', 'same']),
      );
      expect(
        resolved(
          plan,
          select(plan, NoteMergeChoice.local),
        ).pages.single.objects.single.id,
        'local',
      );
      expect(
        () => resolved(plan, select(plan, NoteMergeChoice.both)),
        throwsArgumentError,
      );
    },
  );

  test('without baseline missing objects are choices rather than inferred deletions', () {
    final plan = NoteMergePlan(
      local: projection(
        note([
          page('p', [ink('local')]),
        ]),
      ),
      remote: projection(
        note([
          page('p', [ink('remote')]),
        ]),
      ),
      base: null,
    );
    expect(plan.conflicts.map((c) => c.key).toSet(), {
      'object/local',
      'object/remote',
    });
    final result = resolved(plan, {
      'object/local': NoteMergeChoice.local,
      'object/remote': NoteMergeChoice.remote,
    });
    expect(result.pages.single.objects, hasLength(2));
  });

  test(
    'page additions are retained and order changes have explicit conflict',
    () {
      final b = note([page('a', []), page('b', []), page('c', [])]);
      final l = b.copyWith(
        pages: [b.pages[1], b.pages[0], b.pages[2], page('l', [])],
      );
      final r = b.copyWith(
        pages: [b.pages[0], b.pages[2], b.pages[1], page('r', [])],
      );
      final plan = NoteMergePlan(
        local: projection(l),
        remote: projection(r),
        base: projection(b),
      );
      expect(plan.conflicts.single.key, 'order/pages');
      expect(
        resolved(plan, {
          'order/pages': NoteMergeChoice.local,
        }).pages.map((p) => p.id).toSet(),
        {'a', 'b', 'c', 'l', 'r'},
      );
    },
  );

  test(
    'object move merges with independent edits, divergent moves conflict once',
    () {
      final b = note([
        page('a', [ink('moving')]),
        page('b', []),
        page('c', []),
      ]);
      final l = b.copyWith(
        pages: [
          page('a', []),
          page('b', [ink('moving')]),
          b.pages[2],
        ],
      );
      final r = b.copyWith(
        pages: [
          page('a', [ink('moving'), ink('new')]),
          b.pages[1],
          b.pages[2],
        ],
      );
      final plan = NoteMergePlan(
        local: projection(l),
        remote: projection(r),
        base: projection(b),
      );
      expect(plan.conflicts, isEmpty);
      expect(resolved(plan).pages[1].objects.single.id, 'moving');
      expect(resolved(plan).pages[0].objects.single.id, 'new');
      final moved = NoteMergePlan(
        local: projection(l),
        remote: projection(
          b.copyWith(
            pages: [
              page('a', []),
              b.pages[1],
              page('c', [ink('moving')]),
            ],
          ),
        ),
        base: projection(b),
      );
      expect(moved.conflicts.single.key, 'object/moving');
      expect(
        resolved(
          moved,
          select(moved, NoteMergeChoice.both),
        ).pages.expand((p) => p.objects),
        hasLength(2),
      );
    },
  );

  test(
    'both pages preserve original media bytes and remap links and all ids',
    () {
      final image = Uint8List.fromList([1, 2, 3, 4]);
      final object = NoteObject(
        id: 'img',
        type: ObjectType.image,
        assetId: 'asset',
        groupId: 'g',
        crossPageId: 'cross',
        link: NoteLink(noteId: 'note', pageId: 'p'),
      );
      final b = note([
        page('p', [object]),
      ]);
      final plan = NoteMergePlan(
        local: projection(
          b.copyWith(pages: [b.pages.single.copyWith(width: 300)]),
          images: {'asset': image},
        ),
        remote: projection(
          b.copyWith(pages: [b.pages.single.copyWith(width: 400)]),
          images: {'asset': image},
        ),
        base: projection(b, images: {'asset': image}),
      );
      final result = plan
          .resolve(select(plan, NoteMergeChoice.both))
          .toSnapshot();
      final pages = result.notebooks.single.pages;
      expect(pages, hasLength(2));
      expect(pages[1].objects.single.id, isNot('img'));
      expect(pages[1].objects.single.link!.pageId, pages[1].id);
      expect(result.assetBytes['asset'], image);
      expect(result.assets, hasLength(1));
    },
  );

  test('colliding asset ids retain both exact original byte sequences', () {
    final b = note([page('p', [])]);
    NoteObject image(String id) =>
        NoteObject(id: id, type: ObjectType.image, assetId: 'asset');
    final first = Uint8List.fromList([1, 2]),
        second = Uint8List.fromList([3, 4]);
    final plan = NoteMergePlan(
      local: projection(
        b.copyWith(
          pages: [
            page('p', [image('l')]),
          ],
        ),
        images: {'asset': first},
      ),
      remote: projection(
        b.copyWith(
          pages: [
            page('p', [image('r')]),
          ],
        ),
        images: {'asset': second},
      ),
      base: projection(b),
    );
    expect(plan.conflicts, isEmpty);
    final result = plan.resolve({}).toSnapshot();
    expect(result.assets, hasLength(2));
    expect(
      result.assetBytes.values,
      containsAll([orderedEquals(first), orderedEquals(second)]),
    );
    expect(
      result.notebooks.single.pages.single.objects
          .map((o) => o.assetId)
          .toSet(),
      hasLength(2),
    );
  });

  test('local folder projection wins while conflicting title and outline need selection', () {
    final folder = NoteFolder(id: 'folder', name: '本机目录');
    final b = note([page('p', []), page('q', [])]);
    final l = b.copyWith(
      title: '本机',
      folderId: 'folder',
      chapters: [NoteChapter(id: 'ch', title: '左', pageId: 'p')],
    );
    final r = b.copyWith(
      title: '对方',
      chapters: [NoteChapter(id: 'ch', title: '右', pageId: 'q')],
    );
    final plan = NoteMergePlan(
      local: projection(l, folders: [folder]),
      remote: projection(r),
      base: projection(b),
    );
    expect(
      plan.conflicts.map((c) => c.key),
      containsAll(['metadata/title', 'metadata/chapters']),
    );
    final result = plan
        .resolve(select(plan, NoteMergeChoice.remote))
        .toSnapshot();
    expect(result.notebooks.single.folderId, 'folder');
    expect(result.folders.single.name, '本机目录');
    expect(result.notebooks.single.chapters.single.title, '右');
  });

  test(
    'page removal and newly added chapter cannot silently discard outline',
    () {
      final b = note([page('p', []), page('q', [])]);
      final plan = NoteMergePlan(
        local: projection(b.copyWith(pages: [b.pages[1]])),
        remote: projection(
          b.copyWith(
            chapters: [NoteChapter(id: 'ch', title: '新章节', pageId: 'p')],
          ),
        ),
        base: projection(b),
      );
      expect(plan.conflicts.map((c) => c.key), contains('page/p'));
      expect(
        () => resolved(plan, select(plan, NoteMergeChoice.local)),
        throwsFormatException,
      );
      expect(
        resolved(
          plan,
          select(plan, NoteMergeChoice.remote),
        ).chapters.single.title,
        '新章节',
      );
    },
  );

  test(
    '22 single-sided marks can be resolved as exact pages in one decision',
    () {
      final l = page('p', [
        ink('shared'),
        for (var i = 0; i < 16; i++) ink('l$i'),
      ]);
      final r = page('p', [
        ink('shared'),
        for (var i = 0; i < 6; i++) ink('r$i'),
      ]);
      final plan = NoteMergePlan(
        local: projection(
          note([
            l,
            page('still', [ink('unrelated')]),
          ]),
        ),
        remote: projection(
          note([
            r,
            page('still', [ink('unrelated')]),
          ]),
        ),
        base: null,
      );
      expect(plan.conflicts, hasLength(22));
      for (final c in plan.conflicts) {
        expect(c.pageId, 'p');
        expect(c.oneSidedObject, isTrue);
        expect(c.localPage, isNotNull);
        expect(c.remotePage, isNotNull);
        expect([c.localSummary, c.remoteSummary], isNot(contains('已删除')));
      }
      List<NotePage> keeping(NoteMergeChoice choice) => plan
          .resolve({}, wholePages: {'p': choice})
          .toSnapshot()
          .notebooks
          .single
          .pages;
      expect(keeping(NoteMergeChoice.local).first.toJson(), l.toJson());
      expect(keeping(NoteMergeChoice.remote).first.toJson(), r.toJson());
      final both = keeping(NoteMergeChoice.both);
      expect(both, hasLength(3));
      expect(both.first.toJson(), l.toJson());
      expect(both[1].objects, hasLength(r.objects.length));
      expect(both.last.id, 'still');
      expect(
        both.expand((p) => p.objects).map((o) => o.id).toSet(),
        hasLength(25),
      );
      final combined = resolved(plan, {
        for (final c in plan.conflicts)
          c.key: c.localObject != null
              ? NoteMergeChoice.local
              : NoteMergeChoice.remote,
      });
      expect(combined.pages.first.objects, hasLength(23));
    },
  );

  test(
    'a removed page is a single decision that retains all original contents',
    () {
      final keep = page('a', []);
      final original = page('b', [for (var i = 0; i < 24; i++) ink('j$i')]);
      final edit = original.copyWith(
        objects: [...original.objects, ink('edited')],
      );
      for (final base in [
        projection(note([keep, original])),
        null,
      ]) {
        final plan = NoteMergePlan(
          local: projection(note([keep, edit])),
          remote: projection(note([keep])),
          base: base,
        );
        expect(plan.conflicts.single.key, 'page/b');
        expect(
          plan
              .preview({}, wholePages: {'b': NoteMergeChoice.local})
              .pages
              .last
              .toJson(),
          edit.toJson(),
        );
        expect(
          plan
              .preview({}, wholePages: {'b': NoteMergeChoice.remote})
              .pages
              .single
              .id,
          'a',
        );
      }
    },
  );

  test('exact page keeps its own edit, automated work on another page still merges', () {
    final p = page('p', [ink('pen')]);
    final q = page('q', []);
    final l = page('p', [ink('pen', 4), ink('left')]);
    final r = page('p', [ink('pen', 3), ink('right')]);
    final plan = NoteMergePlan(
      base: projection(note([p, q])),
      local: projection(
        note([
          l,
          page('q', [ink('ql')]),
        ]),
      ),
      remote: projection(
        note([
          r,
          page('q', [ink('qr')]),
        ]),
      ),
    );
    final result = plan.preview({}, wholePages: {'p': NoteMergeChoice.remote});
    expect(result.pages.first.toJson(), r.toJson());
    expect(
      result.pages.last.objects.map((o) => o.id),
      containsAll(['ql', 'qr']),
    );
  });

  test('different notes are rejected', () {
    final n = note([page('p', [])]);
    expect(
      () => NoteMergePlan(
        local: projection(n),
        remote: projection(n.copyWith(id: 'other')),
        base: null,
      ),
      throwsArgumentError,
    );
  });

  test('trash vs writing is one choice, and neither option discards ink', () {
    final original = note([page('p', [])]);
    final trash = projection(original.copyWith(deletedAt: _time));
    final edited = projection(
      note([
        page('p', [ink('after')]),
      ]),
    );
    for (final here in [true, false]) {
      final plan = NoteMergePlan(
        local: here ? trash : edited,
        remote: here ? edited : trash,
        base: projection(original),
      );
      expect(plan.conflicts.single.key, 'metadata/deletedAt');
      for (final side in [NoteMergeChoice.local, NoteMergeChoice.remote]) {
        final output = resolved(plan, select(plan, side));
        expect(
          output.deletedAt != null,
          here == (side == NoteMergeChoice.local),
        );
        expect(output.pages.single.objects.single.id, 'after');
      }
    }
  });

  test('moves preserve the destination path and let the user resolve competing moves', () {
    final base = note([page('p', [])]);
    NoteSyncProjection moved(String folder) => projection(
      base.copyWith(folderId: folder),
      folders: [NoteFolder(id: folder, name: folder == 'math' ? '数学' : '英语')],
    );
    final right = moved('math');
    final edited = projection(
      note([
        page('p', [ink('after')]),
      ]),
    );
    final simple = NoteMergePlan(
      local: edited,
      remote: right,
      base: projection(base),
    );
    final merged = resolved(simple);
    expect(merged.folderId, 'math');
    expect(merged.pages.single.objects.single.id, 'after');
    final conflict = NoteMergePlan(
      local: moved('english'),
      remote: right,
      base: projection(base),
    );
    expect(conflict.conflicts.single.localSummary, '英语');
    expect(conflict.conflicts.single.remoteSummary, '数学');
    expect(
      resolved(conflict, select(conflict, NoteMergeChoice.remote)).folderId,
      'math',
    );
  });

  test('independent writers agree on layering and keep only two automatic reserves', () {
    final base = projection(
      note([
        page('p', [ink('bottom'), ink('top')]),
      ]),
    );
    NoteSyncProjection branch(String id) => projection(
      note([
        page('p', [ink('bottom'), ink('${id}2'), ink('${id}1'), ink('top')]),
        for (final i in [1, 2])
          NotePage(id: 'blank$id$i', automaticBlank: true),
      ]),
    );
    final left = branch('a'), right = branch('b');
    final a = resolved(NoteMergePlan(local: left, remote: right, base: base));
    final b = resolved(NoteMergePlan(local: right, remote: left, base: base));
    expect(a.toJson(), b.toJson());
    expect(a.pages.first.objects.map((o) => o.id), [
      'bottom',
      'a2',
      'a1',
      'b2',
      'b1',
      'top',
    ]);
    expect(a.pages.where((p) => p.automaticBlank), hasLength(2));
  });
}
