import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/feature_defaults.dart';
import 'package:lightweight_notes/data/library_repository.dart';

void main() {
  test('missing feature keys use defaults without mutating legacy settings', () {
    final old = <String, dynamic>{'theme': 'dark'};
    for (final entry in featureDefaults.entries) {
      expect(featureEnabled(old, entry.key), entry.value);
    }
    expect(old, {'theme': 'dark'});
    expect(featureEnabled(old, 'unfinishedStoragePrototype'), false);
  });
  test('explicit off overrides every default-enabled preference', () {
    for (final key in featureDefaults.keys) {
      expect(featureEnabled({key: false}, key), false);
      expect(featureEnabled({key: true}, key), true);
    }
  });
  test('saved opt-outs survive reopen and missing flags remain absent', () async {
    final store = MemoryKeyValueStore();
    final first = await LibraryRepository.open(store: store);
    await first.saveSettings({'adaptiveEraser': false, 'smartErase': false, 'gestureAuditEnabled': false});
    await first.close();
    final reopened = await LibraryRepository.open(store: store);
    for (final key in ['adaptiveEraser', 'smartErase', 'gestureAuditEnabled']) {
      expect(featureEnabled(reopened.settings, key), false);
    }
    expect(reopened.settings.containsKey('shapeAssist'), false);
    expect(featureEnabled(reopened.settings, 'shapeAssist'), true);
    await reopened.close();
  });
}
