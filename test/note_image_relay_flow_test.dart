import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:globalsend_native/runtime_image_edit.dart';
import 'package:image/image.dart' as img;
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/main.dart';
import 'package:lightweight_notes/platform/note_image_access.dart';
import 'package:lightweight_notes/platform/note_sync_controller.dart';
import 'package:lightweight_notes/ui/editor_screen.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'package:material_ui/material_ui.dart';

import 'support/file_account_controller.dart';
import 'support/font_fixtures.dart';
import 'support/test_frame.dart';
import 'support/test_view.dart';

const _device = NoteSyncDevice(
  deviceId: 'remote',
  applicationId: noteGlobalSendApplicationId,
  installationId: 'approved',
  platform: 'windows',
  name: '书房电脑',
);
const _peer = ImageEditPeer(
  deviceId: 'remote',
  applicationId: noteGlobalSendApplicationId,
  installationId: 'approved',
);

NotePage _paper(String id, double width, int color) => NotePage(
  id: id,
  width: width,
  height: 280,
  objects: [
    NoteObject(
      id: 'square-$id',
      type: ObjectType.shape,
      position: const Offset(12, 12),
      width: 30,
      height: 30,
      fillColor: color,
      color: color,
    ),
  ],
);

// Real Dart peer packets and editor. Replace only TLS with an isolated loop.
class _Flow {
  _Flow(this.tester);
  final WidgetTester tester;
  final controller = FakeFileAccountController()..registered = true;
  final capture = GlobalKey();
  late LibraryRepository repository;
  late NoteImageAccess access;
  late ImageEditEndpoint server;
  late ImageEditClient client;
  final receipt = Completer<void>();
  ImageEditState? status;
  img.Image? result;
  Object? failure;
  bool complete = false;
  int reads = 0, writes = 0;
  final commands = <bool>[];

  Future<void> open({bool narrow = false}) async {
    tester.useView(
      narrow ? const Size(360, 780) : const Size(1100, 800),
      textScale: narrow ? 1.7 : 1,
      safeArea: const FakeViewPadding(top: 28, bottom: 20),
    );
    repository = (await tester.runAsync(() async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      await repo.saveSettings({
        'theme': narrow ? 'dark' : 'light',
        'pencilTool': 'pen',
      });
      await repo.saveNotebook(
        Notebook(
          id: 'original',
          title: '原有笔记',
          pages: [
            _paper('first', 300, 0xffff0000),
            _paper('second', 320, 0xff00ff00),
          ],
        ),
      );
      return repo;
    }))!;
    access = NoteImageAccess(repository, 'test')..update([_device]);
    await tester.runAsync(() => access.select(_device, true));
    server = ImageEditEndpoint(
      isAllowed: (peer) => access.sender(peer) != null,
      onRequest: (request) => controller.onImageRequest!(
        access.sender(request.peer)!,
        NativeNoteImageRequest(request),
      ),
    );
    client = ImageEditClient(
      exchange: (packet) async => server.receive(_peer, packet),
      isCurrent: () => true,
    );
    addTearDown(() async {
      server.close();
      if (!receipt.isCompleted) receipt.complete();
      client.cancel();
      await tester.pumpWidget(const SizedBox());
      await settle();
      controller.dispose();
      await tester.runAsync(repository.close);
    });
    await tester.pumpWidget(
      RepaintBoundary(
        key: capture,
        child: NoteSyncScope(
          controller: controller,
          child: NotesApp(repository: repository),
        ),
      ),
    );
    await settle();
  }

  void invite({bool pick = false}) {
    unawaited(
      client
          .run(
            source: pick
                ? null
                : () async {
                    reads++;
                    final source = img.Image(width: 480, height: 360);
                    img.fill(source, color: img.ColorRgb8(250, 246, 233));
                    img.drawRect(
                      source,
                      x1: 20,
                      x2: 460,
                      y1: 20,
                      y2: 340,
                      color: img.ColorRgb8(25, 90, 175),
                      thickness: 3,
                    );
                    return img.encodePng(source);
                  },
            verify: (bytes) async {
              writes++;
              result = img.decodePng(bytes)!;
              await receipt.future;
            },
            onState: (state) {
              status = state;
              if (state.commandApplied case final applied?) {
                commands.add(applied);
              }
            },
          )
          .then<void>(
            (_) => complete = true,
            onError: (Object e) {
              failure = e;
            },
          ),
    );
  }

  Future<void> settle() => waitFor(() => true, settle: true);
  Future<void> waitFor(bool Function() ready, {bool settle = false}) async {
    for (var i = 0; i < (settle ? 10 : 160); i++) {
      await tester.pump(const Duration(milliseconds: 60));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 4)),
      );
      if (!settle && ready()) break;
    }
    expect(ready(), isTrue, reason: 'state=$status, failure=$failure');
    await tester.pump();
  }

  Future<void> shot(String name) async {
    if (!const bool.fromEnvironment('IMAGE_RELAY_CAPTURE')) return;
    await tester.runAsync(
      () => saveTestFrame(
        capture,
        'artifacts/reports/image-relay/$name.jpg',
        jpegQuality: 91,
        rawRgba: true,
      ),
    );
  }

  Future<void> tap(Finder target) async {
    await tester.ensureVisible(target);
    await tester.pump();
    expect(target.hitTestable(), findsOneWidget);
    await tester.tap(target);
    await settle();
  }

  Future<void> edit(String size) async {
    invite();
    await settle();
    expect(reads, 0);
    await shot('invite-$size');
    await tap(find.text('开始编辑'));
    await waitFor(
      () => find
          .byKey(const ValueKey('image-relay-finish'))
          .evaluate()
          .isNotEmpty,
    );
    await settle();
    expect(reads, 1);
    expect(canvas.editor.notebook.pages, hasLength(1));
    final photo = Rect.fromPoints(
      screen(Offset.zero),
      screen(const Offset(480, 360)),
    );
    expect(
      photo.top,
      greaterThan(
        tester.getRect(find.byKey(const ValueKey('image-relay-finish'))).bottom,
      ),
    );
    expect(
      photo.bottom,
      lessThan(tester.getSize(find.byType(NoteCanvas)).height - 20),
    );
    expect(find.byTooltip('笔记与页面'), findsNothing);
  }

  NoteCanvas get canvas => tester.widget<NoteCanvas>(find.byType(NoteCanvas));

  Future<void> sendSecondPage() async {
    invite(pick: true);
    await settle();
    await shot('invite-page-wide');
    await tap(find.text('选择页面'));
    await tester.pumpAndSettle();
    await shot('page-library');
    await tap(find.byKey(const ValueKey('note-card-original')).hitTestable());
    await tap(find.byKey(const ValueKey('relay-page-second')));
    await shot('choice-wide');
    await tap(find.byKey(const ValueKey('relay-send-page')));
    await waitFor(() => result != null);
  }

  Offset screen(Offset p) {
    final canvas = find.byType(NoteCanvas);
    return tester
        .renderObject<RenderBox>(canvas)
        .localToGlobal(tester.state<NoteCanvasState>(canvas).pageToScreen(p));
  }

  Future<void> mark() async {
    final pen = await tester.startGesture(
      screen(const Offset(140, 165)),
      kind: PointerDeviceKind.stylus,
    );
    await pen.moveTo(screen(const Offset(207, 218)));
    await tester.pump(const Duration(milliseconds: 20));
    await pen.moveTo(screen(const Offset(330, 110)));
    await pen.up();
    await settle();
    expect(canvas.editor.canUndo, isTrue);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(
    () => loadTestFonts([
      FixtureFont.sans,
      FixtureFont.genericSans,
      FixtureFont.lucide,
    ]),
  );

  test('exact GS installation plus current directory, independent from notebook grants', () async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    addTearDown(repo.close);
    await repo.selectExchangePeers('test', {'existing-note': 'remote'});
    final access = NoteImageAccess(repo, 'test')..update([_device]);
    expect(access.sender(_peer), isNull);
    await access.select(_device, true);
    expect(access.audience, {'remote'});
    final reopened = NoteImageAccess(repo, 'test');
    await reopened.load();
    expect(reopened.sender(_peer), isNull);
    reopened.update([_device]);
    expect(reopened.sender(_peer), _device);
    for (final peer in [
      const ImageEditPeer(
        deviceId: 'remote',
        applicationId: 'another-app',
        installationId: 'approved',
      ),
      const ImageEditPeer(
        deviceId: 'remote',
        applicationId: noteGlobalSendApplicationId,
        installationId: 'another',
      ),
      const ImageEditPeer(
        deviceId: 'other',
        applicationId: noteGlobalSendApplicationId,
        installationId: 'approved',
      ),
    ]) {
      expect(reopened.sender(peer), isNull);
    }
    final switched = NoteImageAccess(repo, 'other')..update([_device]);
    await switched.load();
    expect(switched.sender(_peer), isNull);
    await reopened.select(_device, false);
    expect(reopened.audience, isEmpty);
    expect(await repo.exchangePeers('test'), {'existing-note': 'remote'});
  });

  testWidgets('declining an invitation never requests the source image', (
    tester,
  ) async {
    final f = _Flow(tester);
    await f.open();
    f.invite();
    await f.settle();
    await f.tap(find.text('拒绝'));
    await f.waitFor(() => f.failure != null);
    expect(f.failure, ImageEditException.cancelled);
    expect(f.reads, 0);
    expect(f.writes, 0);
    expect(find.byType(EditorScreen), findsNothing);
  });

  testWidgets(
    'annotate, remote undo/redo, deliver one PNG, wait for verified receipt',
    (tester) async {
      final f = _Flow(tester);
      await f.open();
      await f.tap(find.byKey(const ValueKey('note-card-original')));
      final original = f.canvas.editor;
      final revision = original.committedRevision;
      await f.edit('wide');
      await f.mark();
      await f.shot('annotated-wide');
      await f.waitFor(() => f.status?.canUndo == true);
      expect(f.client.command(ImageEditCommand.undo), isTrue);
      await f.waitFor(() => f.commands.isNotEmpty);
      expect(f.canvas.editor.page.objects, isEmpty);
      expect(f.client.command(ImageEditCommand.redo), isTrue);
      await f.waitFor(() => f.commands.length == 2);
      expect(f.commands, [true, true]);
      expect(f.canvas.editor.page.objects, isNotEmpty);
      await f.tap(find.byKey(const ValueKey('image-relay-finish')));
      await f.waitFor(() => f.result != null);
      await f.shot('waiting-for-receipt');
      expect(f.complete, isFalse);
      expect(f.canvas.editor, isNot(same(original)));
      expect(f.writes, 1);
      final png = f.result!;
      expect((png.width, png.height), (480, 360));
      expect(png.getPixel(1, 1).r, 250);
      expect(png.getPixel(20, 40).b, 175);
      expect(
        png.any(
          (p) => p.x > 100 && p.x < 345 && p.y > 85 && p.y < 246 && p.r < 185,
        ),
        isTrue,
      );
      f.receipt.complete();
      await f.waitFor(() => f.complete);
      await f.settle();
      expect(f.canvas.editor, same(original));
      expect(original.committedRevision, revision);
      expect(f.repository.catalogEntries, hasLength(1));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'explicit save keeps an editable copy after leaving the invitation',
    (tester) async {
      final f = _Flow(tester);
      await f.open();
      await f.edit('save');
      await f.mark();
      await f.tap(find.byTooltip('更多工具'));
      await f.shot('save-copy');
      await f.tap(find.byKey(const ValueKey('image-relay-save-copy')));
      await f.waitFor(() => f.repository.catalogEntries.length == 2);
      await f.tap(find.byKey(const ValueKey('image-relay-cancel')));
      await f.waitFor(() => f.failure != null);
      await f.settle();
      expect(f.writes, 0);
      final copy = f.repository.catalogEntries.singleWhere(
        (entry) => entry.id != 'original',
      );
      await f.tap(find.byKey(ValueKey('note-card-${copy.id}')));
      expect(f.canvas.editor.page.objects, isNotEmpty);
      expect(f.canvas.editor.page.background.kind, BackgroundKind.image);
      expect(f.canvas.editor.notebook.id, copy.id);
    },
  );

  testWidgets(
    'narrow editor uses only its own history, revocation closes it without a copy',
    (tester) async {
      final f = _Flow(tester);
      await f.open(narrow: true);
      await f.edit('narrow');
      await f.mark();
      await f.shot('annotated-narrow');
      await f.waitFor(() => f.status?.canUndo == true);
      final pen = await tester.startGesture(
        f.screen(const Offset(112, 245)),
        kind: PointerDeviceKind.stylus,
      );
      await pen.moveTo(f.screen(const Offset(145, 249)));
      expect(f.client.command(ImageEditCommand.undo), isTrue);
      await f.waitFor(() => f.commands.isNotEmpty);
      expect(f.commands, [false]);
      await pen.up();
      f.access.update([]);
      f.server.recheck();
      await f.waitFor(() => f.failure != null);
      await f.settle();
      expect(f.writes, 0);
      expect(find.byType(EditorScreen), findsNothing);
      expect(f.repository.catalogEntries, hasLength(1));
    },
  );

  testWidgets(
    'withdrawn invitation reverses during entry without loading an image',
    (tester) async {
      final f = _Flow(tester);
      await f.open(narrow: true);
      f.invite();
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('开始编辑'), findsOneWidget);
      await f.shot('invite-opening');
      f.client.cancel();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      await f.shot('invite-closing');
      await f.settle();
      expect(f.reads, 0);
      expect(find.text('开始编辑'), findsNothing);
      expect(
        find.byKey(const ValueKey('note-card-original')).hitTestable(),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'cancel waiting for a page receipt closes the picker without false success',
    (tester) async {
      final f = _Flow(tester);
      await f.open();
      await f.sendSecondPage();
      await f.shot('page-awaiting-receipt');
      await f.tap(find.text('取消回传'));
      expect(find.text('原有笔记'), findsOneWidget);
      expect(find.text('回传此页'), findsNothing);
      f.receipt.complete();
      await f.waitFor(() => f.failure != null);
      expect(f.complete, isFalse);
      expect(f.writes, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'page request receives only the chosen second sheet, no upload or catalog edits',
    (tester) async {
      final f = _Flow(tester);
      await f.open();
      final before = f.repository.committedCatalogRevision;
      await f.sendSecondPage();
      expect(f.reads, 0);
      expect(f.writes, 1);
      expect((f.result!.width, f.result!.height), (640, 560));
      expect(f.result!.getPixel(50, 50).g, 255);
      expect(f.result!.getPixel(50, 50).r, 0);
      f.receipt.complete();
      await f.waitFor(() => f.complete);
      await f.settle();
      expect(f.repository.committedCatalogRevision, before);
      expect(find.text('原有笔记'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
