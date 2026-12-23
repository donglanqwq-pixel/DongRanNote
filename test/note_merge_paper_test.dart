import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/ui/note_merge_paper.dart';
import 'package:lightweight_notes/ui/note_painter.dart';

void main() {
  late LibraryRepository repository;
  late MediaService media;
  setUp(() async {
    repository = await LibraryRepository.open(store: MemoryKeyValueStore());
    media = MediaService(repository);
  });
  tearDown(() async {
    media.dispose();
    await repository.close();
  });

  testWidgets(
    'original page, tiny and coincident targets, blank cancellation',
    (tester) async {
      String? selected;
      final selections = <String>[];
      final page = NotePage(id: 'page', width: 400, height: 560);
      final regions = {
        'dot-a': const Rect.fromLTWH(100, 100, 0, 0),
        'dot-b': const Rect.fromLTWH(100, 100, 0, 0),
      };
      late StateSetter update;
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: SizedBox(
              width: 400,
              height: 560,
              child: StatefulBuilder(
                builder: (context, setState) {
                  update = setState;
                  return NoteMergePaper(
                    page: page,
                    media: media,
                    regions: regions,
                    selectedKey: selected,
                    resolvedKeys: const {},
                    focusRevision: 0,
                    onSelect: (key) {
                      selections.add(key);
                      update(() => selected = key.isEmpty ? null : key);
                    },
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final viewer = tester.widget<InteractiveViewer>(
        find.byKey(const ValueKey('merge-paper-viewer')),
      );
      final surface = tester.getTopLeft(
        find.byKey(const ValueKey('merge-paper-hit-surface')),
      );
      Offset dot() =>
          surface +
          MatrixUtils.transformPoint(
            viewer.transformationController!.value,
            const Offset(100, 100),
          );
      final beforeSelection = viewer.transformationController!.value.clone();
      await tester.tapAt(dot() + const Offset(8, 0));
      await tester.pumpAndSettle();
      expect(selections.last, 'dot-a');
      expect(viewer.transformationController!.value, beforeSelection);
      await tester.tapAt(dot());
      await tester.pumpAndSettle();
      expect(selections.last, 'dot-b');
      expect(
        viewer.transformationController!.value,
        beforeSelection,
        reason: 'overlapping canvas targets never refit the paper',
      );
      await tester.tapAt(surface + const Offset(20, 20));
      await tester.pumpAndSettle();
      expect(selections.last, '');
      final painter = tester
          .widgetList<CustomPaint>(find.byType(CustomPaint))
          .map((widget) => widget.painter)
          .whereType<NotePainter>()
          .single;
      expect(painter.page, same(page));
      expect(painter.media, same(media));
      await tester.pumpWidget(const SizedBox());
      // The viewer borrows media; removing it must not dispose the owner cache.
      await media.preparePage(page);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('same-page version replacement retains the exact viewport', (
    tester,
  ) async {
    var page = NotePage(id: 'page', width: 400, height: 560);
    String? selected;
    var focusRevision = 0;
    late StateSetter update;
    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) {
            update = setState;
            return NoteMergePaper(
              page: page,
              media: media,
              regions: const {
                'visible': Rect.fromLTWH(100, 100, 2, 2),
                'edge': Rect.fromLTWH(390, 550, 2, 2),
              },
              selectedKey: selected,
              resolvedKeys: const {},
              focusRevision: focusRevision,
              onSelect: (_) {},
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    final controller = tester
        .widget<InteractiveViewer>(
          find.byKey(const ValueKey('merge-paper-viewer')),
        )
        .transformationController!;
    controller.value = Matrix4.identity()
      ..translateByDouble(-100, -80, 0, 1)
      ..scaleByDouble(2, 2, 1, 1);
    final before = controller.value.clone();
    update(() => page = page.copyWith(label: '另一版'));
    await tester.pumpAndSettle();
    expect(controller.value, before);
    update(() {
      selected = 'visible';
      focusRevision++;
    });
    await tester.pumpAndSettle();
    expect(
      controller.value,
      before,
      reason: 'list selection already in view preserves manual context',
    );
    update(() {
      selected = 'edge';
      focusRevision++;
    });
    await tester.pumpAndSettle();
    final scale = controller.value.getMaxScaleOnAxis();
    final size = tester.getSize(find.byType(NoteMergePaper));
    expect(size.width / scale, greaterThanOrEqualTo(page.width * .55));
    final paper = MatrixUtils.transformRect(
      controller.value,
      Offset.zero & page.size,
    );
    expect(paper.top, lessThanOrEqualTo(16.001));
    expect(paper.bottom, greaterThanOrEqualTo(size.height - 16.001));
    final target = MatrixUtils.transformRect(
      controller.value,
      const Rect.fromLTWH(390, 550, 2, 2),
    );
    expect((Offset.zero & size).contains(target.center), isTrue);
    expect(tester.takeException(), isNull);
  });
}
