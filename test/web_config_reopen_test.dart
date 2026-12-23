import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/library_repository.dart';

void main() {
  test(
    'saved configuration and notebook survive repeated repository opens',
    () async {
      final store = MemoryKeyValueStore();
      final initial = await LibraryRepository.open(store: store);
      expect(initial.settings, isEmpty);
      final note = await initial.createNotebook('已保存的笔记');
      await initial.saveSettings({
        'theme': 'dark',
        'smartErase': true,
        'snapStep': 15,
      });
      for (var i = 0; i < 3; i++) {
        final reopened = await LibraryRepository.open(store: store);
        expect(reopened.settings['theme'], 'dark');
        expect(reopened.settings['smartErase'], true);
        expect(reopened.settings['snapStep'], 15);
        expect(reopened.notebook(note.id)!.title, '已保存的笔记');
      }
    },
  );
}
