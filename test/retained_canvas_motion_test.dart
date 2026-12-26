import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/retained_paper_paint.dart';
import 'package:material_ui/material_ui.dart';

import 'canvas_pencil_history_test.dart' as f;
import 'retained_paper_paint_test.dart'
    show runPictures, runRasterGenerations, strokes;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final kind in [BrushKind.pencil, BrushKind.brush]) {
    for (final count in [12, 24]) {
      for (final mixed in [false, true]) {
        testWidgets(
          'fractional actual canvas $kind $count mixed=$mixed retains ink through transaction',
          (tester) async {
            debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
            addTearDown(() => debugDefaultTargetPlatformOverride = null);
            tester.view.physicalSize = const Size(800, 700);
            tester.view.devicePixelRatio = 1;
            addTearDown(tester.view.reset);
            final repo = await LibraryRepository.open(
              store: MemoryKeyValueStore(),
            );
            final objects = strokes(kind, count, width: 9);
            final note = Notebook(
              id: 'note',
              title: 'motion',
              pages: [
                NotePage(id: 'page', width: 400, height: 400, objects: objects),
              ],
            );
            final h = f.Harness(repo, notebook: note);
            try {
              await h.pump(tester);
              // View calibration settles before measuring retained movement.
              await tester.pump(const Duration(milliseconds: 200));
              h.editor.selectIds([
                for (var i = 0; i < count; i++)
                  if (!mixed || i.isEven) '$i',
              ]);
              await tester.pump();
              final paper = tester.widget<RetainedPaperPaint>(
                find.byType(RetainedPaperPaint),
              );
              final cache = paper.painter.inkCache!;
              final recordings = cache.batches.recordings;
              h.editor.beginTransaction('移动');
              var previous = runPictures(tester), replacements = 0;
              var previousGenerations = runRasterGenerations(tester);
              for (var frame = 1; frame <= 20; frame++) {
                h.editor.moveSelectionAcrossPages(
                  Offset(frame * .123456, frame * .876543),
                );
                await tester.pump(const Duration(milliseconds: 16));
                final next = runPictures(tester);
                final generations = runRasterGenerations(tester);
                // First partial movement splits one original ordered run; later
                // frames retain those same run pictures instead of repainting ink.
                if (frame > 1 || !mixed) {
                  expect(next.keys, previous.keys);
                  for (final key in next.keys) {
                    if (generations[key] != previousGenerations[key]) continue;
                    if (!identical(next[key], previous[key])) replacements++;
                  }
                }
                previous = next;
                previousGenerations = generations;
              }
              expect(replacements, 0);
              expect(cache.batches.recordings, recordings);
              final rasterBuilds = paper.rasterCache!.builds;
              h.editor.commitTransaction();
              await tester.pump();
              final committed = runPictures(tester);
              final committedGenerations = runRasterGenerations(tester);
              expect(committed.keys, previous.keys);
              for (final key in previous.keys) {
                if (committedGenerations[key] != previousGenerations[key]) {
                  continue;
                }
                expect(committed[key], same(previous[key]));
              }
              expect(
                paper.rasterCache!.builds - rasterBuilds,
                lessThanOrEqualTo(objects.length),
                reason:
                    'partial-selection source groups already baked at pickup',
              );
              await tester.pump();
              final settled = runPictures(tester);
              final settledGenerations = runRasterGenerations(tester);
              for (final key in committed.keys) {
                if (settledGenerations[key] != committedGenerations[key]) {
                  continue;
                }
                expect(settled[key], same(committed[key]));
              }
              h.editor.undo();
              await tester.pump();
              for (var i = 0; i < count; i++) {
                expect(h.editor.page.objects[i].position, objects[i].position);
                expect(
                  h.editor.page.objects[i].points,
                  same(objects[i].points),
                );
              }
              final result = {
                'brush': kind.name,
                'objects': count,
                'selected': mixed ? count ~/ 2 : count,
                'frames': 20,
                'retained_run_picture_replacements_after_split': replacements,
                'additional_parent_recordings':
                    cache.batches.recordings - recordings,
                'undo_restores_all_positions': true,
                'scope': 'Actual production NoteCanvas with iOS platform override on Windows host; not physical iPad frame timing',
              };
              final output = File(
                'artifacts/reports/verification/retained-paper-integration-20261123/canvas-${kind.name}-$count-$mixed.json',
              );
              output.parent.createSync(recursive: true);
              output.writeAsStringSync(jsonEncode(result));
              expect(tester.takeException(), isNull);
            } finally {
              await tester.pumpWidget(const SizedBox());
              h.coordinator.dispose();
              h.viewport.dispose();
              h.editor.dispose();
              h.media.dispose();
              await tester.runAsync(() async {
                await h.autosave.flush();
                await repo.close();
              });
            }
          },
        );
      }
    }
  }
}
