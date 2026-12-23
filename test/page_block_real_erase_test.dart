import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/data/page_blocks.dart';

void main() {
  test('review: real local eraser should retain untouched long-stroke tail blocks', () {
    const codec = PageBlockCodec();
    final old = NoteObject(
      id: 'o', type: ObjectType.ink, width: 4095, height: 2,
      points: List.generate(4096, (i) => InkPoint(i.toDouble(), 2, time: i * 4.0)),
    );
    final page = NotePage(id: 'p', objects: [old]);
    final before = codec.encode(page);
    final erased = eraseInkObjects([old], [const Offset(0, 2)], radius: 3);
    expect(erased.changed, isTrue);
    expect(erased.objects, isNotEmpty);
    final after = codec.encode(page.copyWith(objects: erased.objects), previous: before.state);
    final oldRefs = before.records.keys.where((k) => k.contains('/points/')).toSet();
    final fresh = after.records.entries.where((e) => e.key.contains('/points/') && !oldRefs.contains(e.key)).toList();
    final retainedSamples = erased.objects.fold<int>(0,(n,o)=>n+o.points.length);
    final bytes = fresh.fold<int>(0,(n,e)=>n+e.value.length);
    print('originalChunks=${oldRefs.length}; newChunks=${fresh.length}; newPointBytes=$bytes; retainedSamples=$retainedSamples; originalSamples=${old.points.length}');
    expect(bytes, lessThan(old.points.length * 48 ~/ 2), reason: 'an eraser confined to the stroke head must not rewrite most of the distant tail');
  });
}
