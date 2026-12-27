import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/library_screen.dart';
import 'package:lightweight_notes/ui/library_note_drag.dart';
import 'package:lightweight_notes/platform/native_drag_source.dart';

void main() {
  for (final platform in [TargetPlatform.windows, TargetPlatform.iOS]) {
    for (final commit in [true, false]) {
      testWidgets(
        '${platform.name} library drag survives source remount and reentry commit=$commit',
        (tester) async {
          debugDefaultTargetPlatformOverride = platform;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);
          tester.view.physicalSize = const Size(1180, 820);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final repo = await LibraryRepository.open(
            store: MemoryKeyValueStore(),
          );
          final folder = await repo.createFolder('Target');
          final note = await repo.createNotebook('Original');
          final messenger = tester.binding.defaultBinaryMessenger;
          final calls = <MethodCall>[];
          final haptics = <MethodCall>[];
          messenger.setMockMethodCallHandler(SystemChannels.platform, (
            call,
          ) async {
            haptics.add(call);
            return null;
          });
          addTearDown(
            () => messenger.setMockMethodCallHandler(
              SystemChannels.platform,
              null,
            ),
          );
          const channel = NativeDragRegistry.channel;
          messenger.setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return null;
          });
          addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
          await tester.pumpWidget(
            MaterialApp(home: LibraryScreen(repository: repo)),
          );
          await tester.pumpAndSettle();
          Future<TestGesture> beginDrag(Finder source) async {
            final before = haptics
                .where(
                  (call) =>
                      call.method == 'HapticFeedback.vibrate' &&
                      call.arguments == 'HapticFeedbackType.selectionClick',
                )
                .length;
            final gesture = await tester.startGesture(
              tester.getCenter(source),
              kind: platform == TargetPlatform.iOS
                  ? PointerDeviceKind.touch
                  : PointerDeviceKind.mouse,
            );
            await tester.pump();
            if (platform == TargetPlatform.iOS) {
              expect(
                find.byKey(const ValueKey('library-drag-preview')),
                findsNothing,
              );
              await tester.pump(
                libraryItemLift + const Duration(milliseconds: 1),
              );
              expect(
                find.byKey(const ValueKey('library-drag-preview')),
                findsNothing,
              );
              await gesture.moveBy(const Offset(libraryItemDragSlop + 4, 0));
              await tester.pump();
              expect(
                find.byKey(const ValueKey('library-drag-preview')),
                findsOneWidget,
                reason: 'Touch must actually lift in Flutter before UIKit takes over',
              );
              expect(
                haptics
                    .where(
                      (call) =>
                          call.method == 'HapticFeedback.vibrate' &&
                          call.arguments == 'HapticFeedbackType.selectionClick',
                    )
                    .length,
                before + 1,
              );
            }
            return gesture;
          }

          final press = await beginDrag(
            find.byKey(ValueKey('note-card-${note.id}')),
          );
          final id =
              (calls.lastWhere((call) => call.method == 'armDrag').arguments
                      as Map)['id']
                  as String;
          Future<Object?> native(String method, Object? arguments) async {
            Object? result;
            await messenger.handlePlatformMessage(
              channel.name,
              const StandardMethodCodec().encodeMethodCall(
                MethodCall(method, arguments),
              ),
              (data) {
                result = const StandardMethodCodec().decodeEnvelope(data!);
              },
            );
            return result;
          }

          await native('retainDrag', id);
          final beforeHandoff = haptics.length;
          await native('dragStarted', id);
          await tester.pump();
          if (platform == TargetPlatform.iOS) {
            expect(
              find.byKey(const ValueKey('library-drag-preview')),
              findsNothing,
            );
            expect(
              find.byKey(const ValueKey('library-drag-return-preview')),
              findsNothing,
            );
            expect(
              haptics.length,
              beforeHandoff,
              reason: 'UIKit handoff must not start the same drag twice',
            );
          }
          expect(await native('localDrag', {'id': id}), false);
          // Rebuilding the source from a card into a row must not cancel the session.
          await tester.tap(find.byTooltip('列表视图'));
          await tester.pumpAndSettle();
          final target = tester.getCenter(
            find.byKey(ValueKey('folder-row-${folder.id}')),
          );
          final point = {'id': id, 'x': target.dx, 'y': target.dy};
          expect(await native('localDrag', point), true);
          expect(await native('localDrag', {'id': id}), false);
          expect(await native('localDrag', point), true);
          if (commit) {
            expect(await native('localDrag', {...point, 'commit': true}), true);
          }
          await native('dragEnded', id);
          await native('dragEnded', id);

          await press.up();
          await tester.pumpAndSettle();
          await repo.flush();
          expect(
            repo.catalogEntry(note.id)!.folderId,
            commit ? folder.id : null,
          );
          expect(repo.catalogEntry(note.id)!.title, 'Original');
          expect(repo.catalogEntries, hasLength(1));
          expect(
            (await repo.loadNotebook(note.id)).pages
                .map((page) => page.toJson())
                .toList(),
            note.pages.map((page) => page.toJson()).toList(),
          );
          expect(calls.where((call) => call.method == 'armDrag'), hasLength(1));
          if (!commit) {
            final secondPress = await beginDrag(
              find.byKey(ValueKey('note-row-${note.id}')),
            );
            final secondId =
                (calls.lastWhere((call) => call.method == 'armDrag').arguments
                        as Map)['id']
                    as String;
            expect(secondId, isNot(id));
            await native('retainDrag', secondId);
            await native('dragStarted', secondId);
            await native('dragEnded', id);
            expect(
              await native('localDrag', {...point, 'commit': true}),
              false,
            );
            expect(await native('localDrag', {...point, 'id': secondId}), true);
            await native('dragEnded', secondId);
            await native('releaseDrag', secondId);
            await secondPress.up();
          }
          await native('releaseDrag', id);
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
          await repo.close();
        },
      );
    }
  }
}
