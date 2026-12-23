import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/page_block_store.dart';

void main() {
  test('review: first snapshot on metadata-only legacy save converts every page atomically', () async {
    final raw = MemoryKeyValueStore();
    final legacy = await LibraryRepository.open(store: raw);
    await legacy.saveNotebook(
      Notebook(
        id: 'n',
        title: 'legacy',
        pages: [
          NotePage(id: 'p', label: 'first'),
          NotePage(id: 'q', label: 'second'),
        ],
      ),
    );
    final beforeP = raw.records['page/n/p']!.toList();
    final beforeQ = raw.records['page/n/q']!.toList();
    final store = await PageBlockStore.open(
      raw,
      snapshots: AutomaticSnapshotPolicy(interval: const Duration(minutes: 15)),
      now: () => DateTime.utc(2026, 11, 15, 12),
    );
    final repo = await LibraryRepository.open(store: store);
    raw.failNextCommit = true;
    await expectLater(repo.setPinned('n', true), throwsStateError);
    expect(raw.records['page/n/p'], beforeP);
    expect(raw.records['page/n/q'], beforeQ);
    expect(await repo.noteSnapshots('n'), isEmpty);
    await repo.setPinned('n', true);
    expect(raw.records.containsKey('page/n/p'), isFalse);
    expect(raw.records.containsKey('page/n/q'), isFalse);
    final saved = (await repo.noteSnapshots('n')).single;
    final reloaded = await LibraryRepository.open(
      store: await PageBlockStore.open(raw),
    );
    expect(reloaded.notebook('n')!.pages.map((p) => p.label), [
      'first',
      'second',
    ]);
    await reloaded.restoreNoteSnapshot('n', saved.id);
    expect(reloaded.notebook('n')!.pages.map((p) => p.label), [
      'first',
      'second',
    ]);
    expect((await reloaded.checkIntegrity()).isValid, isTrue);
  });
}
