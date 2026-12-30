import 'support/test_view.dart';
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/platform/browser_note_drag.dart';
import 'package:lightweight_notes/platform/native_drag_source.dart';
import 'package:lightweight_notes/ui/library_note_drag.dart';
import 'package:lightweight_notes/ui/library_screen.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  for (final platform in [TargetPlatform.iOS, TargetPlatform.windows]) {
    testWidgets('$platform never substitutes the first file of a batch', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      var preparations = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: NativeDragSource(
            prepareFiles: () {
              preparations++;
              return [
                DragFileOffer(
                  'one.dlnote',
                  'application/octet-stream',
                  1,
                  () async => Uint8List.fromList([1]),
                ),
              ];
            },
            child: const SizedBox.expand(),
          ),
        ),
      );
      await tester.tapAt(const Offset(200, 200));
      expect(preparations, 0);
    });
  }

  testWidgets('Android batch retains and reads every file by index', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final calls = <MethodCall>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(NativeDragRegistry.channel, (
      call,
    ) async {
      calls.add(call);
      return null;
    });
    addTearDown(
      () =>
          messenger.setMockMethodCallHandler(NativeDragRegistry.channel, null),
    );
    final first = Completer<Uint8List?>();
    var reads = 0;
    final files = [
      DragFileOffer(
        'one.dlnote',
        'application/vnd.lightweightnotes.document',
        1,
        () {
          reads++;
          return first.future;
        },
      ),
      DragFileOffer(
        'two.dlnote',
        'application/vnd.lightweightnotes.document',
        2,
        () async => Uint8List.fromList([2, 3]),
      ),
    ];
    var preparations = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: NativeDragSource(
          prepareFiles: () {
            preparations++;
            return files;
          },
          count: 2,
          child: const SizedBox.expand(),
        ),
      ),
    );
    expect(preparations, 0);
    final pointer = await tester.startGesture(const Offset(200, 200));
    await tester.pump();
    final offer = calls.single.arguments as Map;
    expect(preparations, 1);
    final id = offer['id'] as String;
    NativeDragRegistry.retain(id);
    expect(offer['files'], [
      {'name': 'one.dlnote', 'mimeType': files.first.mime},
      {'name': 'two.dlnote', 'mimeType': files.last.mime},
    ]);
    expect(offer['count'], 2);
    expect(await NativeDragRegistry.prepare(id), isNull);
    expect(await NativeDragRegistry.prepare(id, 2), isNull);
    final a = NativeDragRegistry.prepare(id, 0);
    final b = NativeDragRegistry.prepare(id, 0);
    expect(reads, 1);
    expect(await NativeDragRegistry.prepare(id, 1), [2, 3]);
    first.complete(Uint8List.fromList([1]));
    expect(await a, [1]);
    expect(await b, [1]);
    await pointer.up();
    NativeDragRegistry.release(id);
    expect(await NativeDragRegistry.prepare(id, 1), isNull);
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets(
      '$platform selection exports all notes and mixed folders stay local',
      (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        tester.useView(const Size(1200, 1000));
        final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
        final first = await repo.createNotebook('一');
        final second = await repo.createNotebook('二');
        final folder = await repo.createFolder('夹');
        await tester.pumpWidget(
          MaterialApp(home: LibraryScreen(repository: repo)),
        );
        await tester.pumpAndSettle();
        final sourceFinder = find.byKey(
          ValueKey('note-drag-source-${first.id}'),
        );
        final native = find.descendant(
          of: sourceFinder,
          matching: find.byType(NativeDragSource),
        );
        NativeDragPreview? preview() => tester
            .widget<NativeDragSource>(native)
            .preview!(tester.getCenter(sourceFinder));
        Future<void> expectSystemPreview() async {
          for (var i = 0; i < 50 && preview() == null; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 20)),
            );
            await tester.pump();
          }
          final picture = preview()!;
          expect(picture.bytes.take(8), [137, 80, 78, 71, 13, 10, 26, 10]);
          expect(picture.size.width, 64);
        }

        await expectSystemPreview();
        await tester.tap(find.byKey(const ValueKey('library-select')));
        await tester.pumpAndSettle();
        for (final id in [first.id, second.id]) {
          await tester.tap(find.byKey(ValueKey('note-select-$id')));
          await tester.pumpAndSettle();
        }
        if (platform == TargetPlatform.android) {
          await expectSystemPreview();
        } else {
          expect(preview(), isNull);
        }
        var source = tester.widget<LibraryNoteDragSource>(sourceFinder);
        expect(source.prepareFiles!().map((file) => file.name), [
          '一.dlnote',
          '二.dlnote',
        ]);
        expect(source.count, 2);
        expect(source.file, isNull);
        expect(source.localOnly, isTrue);
        await tester.tap(find.byKey(ValueKey('folder-select-${folder.id}')));
        await tester.pumpAndSettle();
        source = tester.widget<LibraryNoteDragSource>(sourceFinder);
        expect(source.prepareFiles, isNull);
        expect(source.count, 3);
        expect(
          preview(),
          isNull,
          reason: 'Mixed selection has no system offer',
        );
        final pointer = await tester.startGesture(
          tester.getCenter(find.byKey(ValueKey('note-card-${first.id}'))),
          kind: PointerDeviceKind.mouse,
        );
        await pointer.moveBy(const Offset(30, 0));
        await tester.pump();
        expect(
          find.byKey(const ValueKey('library-drag-count')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('library-drag-count')),
            matching: find.text('3'),
          ),
          findsOneWidget,
        );
        await pointer.cancel();
        await tester.pumpAndSettle();
        expect(repo.catalogEntry(first.id)!.deletedAt, isNull);
        await tester.pumpWidget(const SizedBox());
        await repo.close();
      },
    );
  }
}
