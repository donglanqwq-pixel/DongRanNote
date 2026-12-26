import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:lightweight_notes/ui/library_note_drag.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:web/web.dart' as web;
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/library_screen.dart';
import 'package:lightweight_notes/platform/browser_note_drag.dart';

void main() {
  testWidgets('library right click uses the copy menu only on visible cards', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1100, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final prepared = (await tester.runAsync(() async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final note = await repo.createNotebook('Browser copy source');
      return (repo, note);
    }))!;
    final (repo, note) = prepared;
    Future<void> settleLibrary() async {
      for (var frame = 0; frame < 100; frame++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 50));
        if (!tester.binding.hasScheduledFrame) return;
      }
      fail('Library did not become idle after asynchronous work completed');
    }

    await tester.pumpWidget(MaterialApp(home: LibraryScreen(repository: repo)));
    await settleLibrary();
    web.MouseEvent contextAt(Offset position) => web.MouseEvent(
      'contextmenu',
      web.MouseEventInit(
        button: 2,
        clientX: position.dx.round(),
        clientY: position.dy.round(),
        bubbles: true,
        cancelable: true,
      ),
    );
    final blank = contextAt(const Offset(1050, 700));
    web.window.dispatchEvent(blank);
    expect(blank.defaultPrevented, isFalse);
    final point = tester.getCenter(
      find.byKey(ValueKey('note-card-${note.id}')),
    );
    final event = contextAt(point);
    web.window.dispatchEvent(event);
    expect(event.defaultPrevented, isTrue);
    await settleLibrary();
    expect(find.text('复制笔记'), findsOneWidget);
    await tester.tap(find.text('复制笔记'));
    await tester.runAsync(repo.flush);
    await settleLibrary();
    expect(repo.catalogEntries, hasLength(2));
    await tester.tap(find.byTooltip('列表视图'));
    await settleLibrary();
    final row = find.byKey(ValueKey('note-row-${note.id}'));
    final outer = tester.getRect(row);
    final tile = tester.getRect(
      find.descendant(of: row, matching: find.byType(ListTile)),
    );
    final gap = Offset(outer.center.dx, outer.bottom - 5);
    expect(tile.contains(gap), isFalse);
    final gapEvent = contextAt(gap);
    web.window.dispatchEvent(gapEvent);
    expect(gapEvent.defaultPrevented, isFalse);
    final rowEvent = contextAt(tile.center);
    web.window.dispatchEvent(rowEvent);
    expect(rowEvent.defaultPrevented, isTrue);
    await settleLibrary();
    expect(find.text('复制笔记'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    final afterDispose = contextAt(point);
    web.window.dispatchEvent(afterDispose);
    expect(afterDispose.defaultPrevented, isFalse);
    await tester.runAsync(repo.close);
  });

  for (final end in [
    'pointer leaves',
    'cancel',
    'window blur',
    'dragend',
    'dispose',
  ]) {
    test(
      '$end cancels speculative export without calling the native reader',
      () async {
        final element = web.HTMLDivElement();
        web.document.body!.appendChild(element);
        final entered = Completer<bool Function()>();
        final finish = Completer<void>();
        var nativeReads = 0;
        final file = DragFileOffer(
          'test.dlnote',
          'application/octet-stream',
          1,
          () async {
            nativeReads++;
            return null;
          },
          prefetch: (current) async {
            entered.complete(current);
            await finish.future;
            return current() ? Uint8List.fromList([1]) : null;
          },
        );
        final bridge = BrowserNoteDragImplementation(
          sourceAt: (point) => point.dx < 50
              ? BrowserNoteDragSource('note', Offset.zero, () {}, file: file)
              : null,
          targetAt: (_, _, _) => false,
          onEnd: () {},
        );
        void hover(int x) => element.dispatchEvent(
          web.PointerEvent(
            'pointermove',
            web.PointerEventInit(
              pointerType: 'mouse',
              isPrimary: true,
              clientX: x,
              bubbles: true,
            ),
          ),
        );
        try {
          hover(10);
          final current = await entered.future;
          expect(current(), isTrue);
          switch (end) {
            case 'pointer leaves':
              hover(100);
            case 'cancel':
              bridge.cancel();
            case 'dispose':
              bridge.dispose();
            case 'window blur':
              web.window.dispatchEvent(web.FocusEvent('blur'));
            case 'dragend':
              element.dispatchEvent(
                web.DragEvent('dragend', web.DragEventInit(bubbles: true)),
              );
          }
          expect(current(), isFalse);
          expect(nativeReads, 0);
        } finally {
          finish.complete();
          bridge.dispose();
          element.remove();
        }
      },
    );
  }

  test(
    'same file drag offers a native file and a private local move token',
    () async {
      var starts = 0, moves = 0;
      final element = web.HTMLDivElement();
      web.document.body!.appendChild(element);
      final file = DragFileOffer(
        '课堂.dlnote',
        'application/vnd.lightweightnotes.document',
        1,
        () async => Uint8List.fromList([1, 2, 3]),
      );
      final bridge = BrowserNoteDragImplementation(
        sourceAt: (_) => BrowserNoteDragSource(
          'note',
          Offset.zero,
          () => starts++,
          file: file,
        ),
        targetAt: (_, _, commit) {
          if (commit) moves++;
          return true;
        },
        onEnd: () {},
      );
      try {
        void pointer(String type, {int x = 10, int buttons = 0}) =>
            element.dispatchEvent(
              web.PointerEvent(
                type,
                web.PointerEventInit(
                  pointerType: 'mouse',
                  isPrimary: true,
                  button: 0,
                  buttons: buttons,
                  clientX: x,
                  bubbles: true,
                ),
              ),
            );
        void drag(String type, web.DataTransfer data) => element.dispatchEvent(
          web.DragEvent(
            type,
            web.DragEventInit(
              dataTransfer: data,
              bubbles: true,
              cancelable: true,
            ),
          ),
        );
        pointer('pointermove');
        await Future<void>.delayed(const Duration(milliseconds: 300));
        pointer('pointerdown', buttons: 1);
        element.dispatchEvent(web.FocusEvent('blur'));
        expect(element.draggable, isTrue);
        final data = web.DataTransfer();
        drag('dragstart', data);
        expect(starts, 1);
        expect(data.getData('application/x-dongrannote-internal-note'), 'note');
        expect(data.files.item(0)?.name, '课堂.dlnote');
        expect(
          data.getData('DownloadURL'),
          startsWith(
            'application/vnd.lightweightnotes.document:课堂.dlnote:blob:',
          ),
        );
        // A window losing focus while the native drag is active does not end
        // that drag. It may return and drop into a local folder.
        web.window.dispatchEvent(web.FocusEvent('blur'));
        expect(element.draggable, isTrue);
        drag('drop', data);
        drag('drop', data);
        expect(moves, 1);
        expect(element.draggable, isFalse);
      } finally {
        bridge.dispose();
        element.remove();
      }
    },
  );

  test(
    'stationary hold exports text; early movement permanently opts out',
    () async {
      final element = web.HTMLDivElement();
      web.document.body!.appendChild(element);
      var starts = 0;
      final bridge = BrowserNoteDragImplementation(
        sourceAt: (_) => BrowserNoteDragSource(
          'text',
          Offset.zero,
          () => starts++,
          text: '批注',
          hold: const Duration(milliseconds: 60),
        ),
        targetAt: (_, _, _) => false,
        onEnd: () {},
      );
      void pointer(String type, int x) => element.dispatchEvent(
        web.PointerEvent(
          type,
          web.PointerEventInit(
            pointerType: 'mouse',
            isPrimary: true,
            button: 0,
            buttons: 1,
            clientX: x,
            bubbles: true,
          ),
        ),
      );
      web.DataTransfer start() {
        final data = web.DataTransfer();
        element.dispatchEvent(
          web.DragEvent(
            'dragstart',
            web.DragEventInit(
              dataTransfer: data,
              bubbles: true,
              cancelable: true,
            ),
          ),
        );
        return data;
      }

      try {
        pointer('pointerdown', 10);
        pointer('pointermove', 25);
        await Future<void>.delayed(const Duration(milliseconds: 80));
        expect(start().getData('text/plain'), '');
        expect(starts, 0);
        pointer('pointerdown', 10);
        pointer('pointermove', 12);
        await Future<void>.delayed(const Duration(milliseconds: 80));
        expect(start().getData('text/plain'), '批注');
        expect(starts, 1);
      } finally {
        bridge.dispose();
        element.remove();
      }
    },
  );

  testWidgets(
    'real Flutter DOM adopts internal drag once and rejects foreign drops',
    (tester) async {
      tester.view.physicalSize = const Size(1400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final folder = await repo.createFolder('Drop target');
      final note = await repo.createNotebook('Native source');
      await tester.pumpWidget(
        MaterialApp(home: LibraryScreen(repository: repo)),
      );
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 600));
      });
      await tester.pumpAndSettle();
      for (final (tooltip, width) in [('列表视图', 24), ('网格视图', 64)]) {
        await tester.tap(find.byTooltip(tooltip));
        await tester.pumpAndSettle();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 150)),
        );
        await tester.pumpAndSettle();
        final images = web.document.querySelectorAll('img[aria-hidden="true"]');
        expect(
          images.length,
          1,
          reason: 'outgoing source must not evict the incoming source snapshot',
        );
        final preview = images.item(0)! as web.HTMLImageElement;
        expect(preview.width, width);
        expect(preview.naturalWidth, width);
      }
      final source = tester.getCenter(
        find.byKey(ValueKey('note-card-${note.id}')),
      );
      final destination = tester.getCenter(
        find.byKey(ValueKey('folder-card-${folder.id}')),
      );
      final element =
          web.document.elementFromPoint(source.dx, source.dy)!
              as web.HTMLElement;
      final original = element.getAttribute('draggable');
      void down(Offset point, {String pointerType = 'mouse'}) =>
          element.dispatchEvent(
            web.PointerEvent(
              'pointerdown',
              web.PointerEventInit(
                clientX: point.dx.round(),
                clientY: point.dy.round(),
                pointerId: 91,
                pointerType: pointerType,
                isPrimary: true,
                buttons: 1,
                button: 0,
                bubbles: true,
                cancelable: true,
              ),
            ),
          );
      web.DragEvent drag(String type, Offset point, web.DataTransfer transfer) {
        final e = web.DragEvent(
          type,
          web.DragEventInit(
            clientX: point.dx.round(),
            clientY: point.dy.round(),
            dataTransfer: transfer,
            bubbles: true,
            cancelable: true,
          ),
        );
        element.dispatchEvent(e);
        return e;
      }

      // No session: a forged note ID and external file-like drop are ignored.
      final foreign = web.DataTransfer()
        ..setData('application/x-dongrannote-internal-note', note.id);
      expect(drag('drop', destination, foreign).defaultPrevented, false);
      expect(repo.notebook(note.id)!.folderId, isNull);
      down(source, pointerType: 'touch');
      expect(element.getAttribute('draggable'), original);
      element.dispatchEvent(
        web.PointerEvent(
          'pointerup',
          web.PointerEventInit(
            bubbles: true,
            pointerType: 'touch',
            pointerId: 91,
            isPrimary: true,
            button: 0,
            buttons: 0,
            clientX: source.dx.round(),
            clientY: source.dy.round(),
          ),
        ),
      );
      down(source);
      expect(
        element.draggable,
        true,
        reason: 'snapshot loaded and actual Flutter hit path accepts source',
      );
      final transfer = web.DataTransfer();
      drag('dragstart', source, transfer);
      expect(
        transfer.getData('application/x-dongrannote-internal-note'),
        note.id,
      );
      await tester.pump();
      expect(drag('dragover', destination, transfer).defaultPrevented, true);
      expect(drag('drop', destination, transfer).defaultPrevented, true);
      // Replayed DOM drop must not submit twice.
      expect(drag('drop', destination, transfer).defaultPrevented, false);
      await tester.pumpAndSettle();
      expect(repo.notebook(note.id)!.folderId, folder.id);
      expect(element.getAttribute('draggable'), original);
      expect(find.byKey(const ValueKey('library-drag-preview')), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await repo.close();
      expect(tester.takeException(), isNull);
    },
    timeout: const Timeout(Duration(seconds: 60)),
  );

  testWidgets(
    'unready, disabled, covered sources and touch or pen are never cloned',
    (tester) async {
      for (final scenario in [
        'unready',
        'disabled',
        'covered',
        'touch',
        'pen',
      ]) {
        final coordinator = LibraryNoteDragCoordinator(
          enabled: () => true,
          onStart: (_) {},
          onEnd: () {},
          onHover: (_) {},
        );
        final revision = Object();
        final sourceKey = GlobalKey();
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Stack(
                children: [
                  Center(
                    child: SizedBox(
                      width: 120,
                      height: 180,
                      child: LibraryNoteDragSource(
                        key: sourceKey,
                        id: scenario,
                        enabled: scenario != 'disabled',
                        coordinator: coordinator,
                        aspectRatio: 2 / 3,
                        revision: revision,
                        builder: (previewKey, ready) {
                          return LibraryDragPreviewBoundary(
                            key: previewKey,
                            onPaintReady: scenario != 'unready' ? ready : null,
                            child: const ColoredBox(color: Colors.white),
                          );
                        },
                      ),
                    ),
                  ),
                  if (scenario == 'covered')
                    const Positioned.fill(
                      child: ColoredBox(color: Colors.black),
                    ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pumpAndSettle();
        final point = tester.getCenter(find.byKey(sourceKey));
        final element =
            web.document.elementFromPoint(point.dx, point.dy)!
                as web.HTMLElement;
        final original = element.getAttribute('draggable');
        final seen = <web.Event>[];
        final listener = ((web.Event event) {
          seen.add(event);
        }).toJS;
        web.document.addEventListener(
          'pointerdown',
          listener,
          web.AddEventListenerOptions(capture: true),
        );
        final kind = scenario == 'touch'
            ? 'touch'
            : scenario == 'pen'
            ? 'pen'
            : 'mouse';
        final down = web.PointerEvent(
          'pointerdown',
          web.PointerEventInit(
            pointerType: kind,
            pointerId: 101,
            isPrimary: true,
            buttons: 1,
            button: 0,
            clientX: point.dx.round(),
            clientY: point.dy.round(),
            bubbles: true,
            cancelable: true,
          ),
        );
        element.dispatchEvent(down);
        expect(seen, [same(down)], reason: scenario);
        expect(element.getAttribute('draggable'), original, reason: scenario);
        element.dispatchEvent(
          web.PointerEvent(
            'pointerup',
            web.PointerEventInit(
              pointerType: kind,
              pointerId: 101,
              isPrimary: true,
              buttons: 0,
              button: 0,
              clientX: point.dx.round(),
              clientY: point.dy.round(),
              bubbles: true,
            ),
          ),
        );
        web.document.removeEventListener(
          'pointerdown',
          listener,
          web.EventListenerOptions(capture: true),
        );
        await tester.pumpWidget(const SizedBox());
        coordinator.dispose();
      }
    },
    timeout: const Timeout(Duration(seconds: 60)),
  );
}
