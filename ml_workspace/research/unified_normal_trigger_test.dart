// Execute the currently triggering normal source prefix after a range change.
import 'dart:convert';
import 'dart:io';
import 'dart:ui';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/scribble.dart';
import 'package:lightweight_notes/core/scribble_repeat.dart';
import 'package:lightweight_notes/core/scribble_eraser.dart';

void main() {
  test('current unified normal trigger still has no editing effect', () {
    final output=File(const String.fromEnvironment('NORMAL_OUTPUT'));
    expect(output.existsSync(),false);
    final data=jsonDecode(utf8.decode(gzip.decode(File(
      const String.fromEnvironment('NORMAL_INPUT')).readAsBytesSync()))) as Map;
    final model=ScribbleEraseRecognizer.fromJson(
      File('assets/models/scribble_intent_v2.json').readAsStringSync());
    final rows=<Map<String,dynamic>>[];
    var sourceCount=0,found=0;
    for(final entry in data.entries) {
      final page=entry.value;
      for(final sample in page['samples']) {
        sourceCount++;
        if(sample['id']!='N7858')continue;
        found++;
        final all=[for(final j in page['objects'])NoteObject.fromJson(j)];
        final objects=all.take(sample['prefix'] as int).toList();
        final before=jsonEncode([for(final o in objects)o.toJson()]);
        final path=[for(final p in sample['pts'])Offset(p[0]*1.0,p[1]*1.0)];
        for(final mode in ScribbleSensitivity.values) {
          final decision=model.classify(path,sensitivity:mode,
            hasInkTargets:sample['stored_targets'],repeatedBodyContext:()=>[
              ScribbleRepeatPage(clip:Rect.fromLTWH(0,0,page['width']*1.0,page['height']*1.0),objects:objects)]);
          expect(decision.isErase,mode!=ScribbleSensitivity.conservative);
          final erased=decision.isErase?eraseScribbleInk(objects,path):null;
          expect(erased?.changed??false,false);expect(erased?.aborted??false,false);
          expect(jsonEncode([for(final o in objects)o.toJson()]),before);
          rows.add({'id':sample['id'],'page_key':entry.key,'prefix_count':objects.length,
            'mode':mode.name,'triggered':decision.isErase,'actual_edit':false,'aborted':false});
        }
      }
    }
    expect(sourceCount,9823);expect(found,1);
    output.writeAsStringSync(jsonEncode({'role':'current_trigger_effect_only_not_full_normal_refit',
      'normal_source_samples':sourceCount,'unique_trigger_inputs':found,'rows':rows}));
  });
}
