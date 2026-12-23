import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';

class _BlockedPdfMedia extends MediaService {
  _BlockedPdfMedia(super.repository);
  final initialized = Completer<void>();
  final release = Completer<void>();
  int reads = 0;
  @override
  Future<void> initializePdf() {
    if (!initialized.isCompleted) initialized.complete();
    return release.future;
  }

  @override
  Future<Uint8List> bytes(String id) async {
    reads++;
    throw StateError('An obsolete display request must not read source bytes');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'obsolete PDF display request stops before source bytes are loaded',
    () async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final media = _BlockedPdfMedia(repo);
      final oldPage = NotePage(
        id: 'old',
        background: const PageBackground(
          kind: BackgroundKind.pdf,
          assetId: 'old-pdf',
        ),
      );
      final work = media.preparePages([oldPage], imageDemandsByAsset: const {});
      await media.initialized.future;
      media.pinPages([NotePage(id: 'new')], imageDemandsByAsset: const {});
      media.release.complete();
      await work; // Superseded display work is not a user-visible load failure.
      expect(media.reads, 0);
      expect(media.errors, isEmpty);
      expect(media.cachedImageCount, 0);
      media.dispose();
    },
  );
}
