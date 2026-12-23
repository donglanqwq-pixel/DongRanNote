import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/note_canvas.dart';
import 'canvas_pencil_history_test.dart' as fixture;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('failed native history retains observed ink and existing target', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(fixture.channel, (call) async {
      if (call.method == 'claimStroke') return {'status':'ok','epoch':1,'token':1};
      if (call.method == 'takeStroke') return {'status':'unavailable','reason':'sample_limit_exceeded'};
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(fixture.channel, null));
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final h = fixture.Harness(repo);
    final recognizer = ScribbleEraseRecognizer.fromJson(File('assets/models/model_config.json').readAsStringSync());
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Padding(
      padding: const EdgeInsets.only(left:20, top:30),
      child: NoteCanvas(key:h.key, editor:h.editor, media:h.media, viewport:h.viewport,
        coordinator:h.coordinator, brush: const BrushPreset(),
        settings: const {'shapeAssist':false,'smartErase':true,'gestureAuditEnabled':false}, recognizer:recognizer),
    ))));
    await tester.pumpAndSettle();
    h.viewport.setTransform(scale:1, rotation:0, translation:Offset.zero);
    await tester.pump();
    final target = h.editor.addInk([const InkPoint(140,170),const InkPoint(150,170,time:20)], const BrushPreset(width:1));
    final path = List.generate(15, (i) => Offset(i.isEven ? 80 : 220, 150+i*4.0));
    expect(recognizer.classify(path, durationMs:560).isErase, isTrue);
    await tester.sendEventToBinding(PointerDownEvent(pointer:1,device:101,kind:PointerDeviceKind.stylus,
      position:path.first+const Offset(20,30),timeStamp:const Duration(microseconds:100000),pressure:.3));
    for(var i=1;i<path.length;i++) {
      await tester.sendEventToBinding(PointerMoveEvent(pointer:1,device:101,kind:PointerDeviceKind.stylus,
        position:path[i]+const Offset(20,30),timeStamp:Duration(microseconds:100000+i*40000),pressure:.3));
    }
    await tester.sendEventToBinding(PointerUpEvent(pointer:1,device:101,kind:PointerDeviceKind.stylus,
      position:path.last+const Offset(20,30),timeStamp:const Duration(microseconds:660000)));
    await tester.pump(); await tester.pump();
    await h.key.currentState!.settleInput();
    await tester.pump();
    final objects = h.editor.page.objects.toList();
    final notice = find.text('部分触控笔历史采样读取失败，已保留当前笔画。').evaluate().length;
    print('REVIEW_PROBE objects=${objects.length}; originalRetained=${objects.any((o)=>o.id==target.id)}; failureNoticeCount=$notice');
    await h.close(tester);
    expect(objects.any((o)=>o.id==target.id), isTrue, reason:'Native history failure must preserve existing content');
    expect(objects.length,2,reason:'Observed Flutter stroke must be retained as ink');
  });
}
