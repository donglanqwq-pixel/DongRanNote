import 'dart:convert';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/gesture_audit.dart';
import 'package:lightweight_notes/core/viewport.dart';

Map<String, dynamic> dump(GestureAudit a) =>
    jsonDecode(utf8.decode(a.exportBytes())) as Map<String, dynamic>;
void start(GestureAudit a, int id) => a.start(
  id,
  trackpad: false,
  size: const Size(400, 600),
  pixelRatio: 2,
  viewport: const ViewportSnapshot(Offset.zero, 1, 0),
  contacts: {1: const Offset(10, 20), 2: const Offset(40, 50)},
  objectCount: 5000,
  pageCount: 3,
);

void main() {
  test('nested scribble timing keeps intent, execution and CPU pipeline distinct', () {
    final audit = GestureAudit();
    var objects = 7;
    final changed = audit.operation(
      1,
      GestureAuditOperation.scribblePipeline,
      objectCount: () => objects,
      samples: 40,
      run: () {
        final intent = audit.operation(
          1,
          GestureAuditOperation.scribbleIntent,
          objectCount: () => objects,
          samples: 40,
          run: () => true,
        );
        if (!intent) return false;
        return audit.operation(
          1,
          GestureAuditOperation.scribbleErase,
          objectCount: () => objects,
          samples: 40,
          run: () { objects = 4; return true; },
        );
      },
    );
    expect(changed, isTrue);
    final events = dump(audit)['events'] as List;
    expect(events.map((e) => e['operation']),
        ['scribbleIntent', 'scribbleErase', 'scribblePipeline']);
    expect(events.first['objects_before'], 7);
    expect(events.first['objects_after'], 7);
    expect(events.last['objects_before'], 7);
    expect(events.last['objects_after'], 4);
    expect(events.every((e) => e['completed'] == true), isTrue);
    expect(events.last['duration_us'], greaterThanOrEqualTo(
        events.first['duration_us'] + events[1]['duration_us']));
  });
  test('input diagnostics are bounded, disabled with audit and contain no ink geometry', () {
    final a = GestureAudit(capacity: 3);
    for (var i = 0; i < 5; i++) {
      a.inputBoundary(1, phase: 'action-commit', device: 'stylus',
        samples: 12, objectsBefore: i, objectsAfter: i + 1, handlerCompleted: true);
    }
    final data = dump(a);
    expect(data['events'], hasLength(3));
    expect(data['dropped'], 2);
    for (final event in data['events'] as List) {
      expect((event as Map).keys, isNot(contains('xy')));
      expect(event.keys, isNot(contains('points')));
      expect(event['samples'], 12);
    }
    a.setEnabled(false);
    a.inputBoundary(1, phase: 'down', device: 'touch');
    expect(a.count, 0);
  });
  test('default on; navigation only; bounded records and separate clocks', () {
    var clock = 0;
    final a = GestureAudit(capacity: 4, nowMicros: () => clock++);
    expect(a.enabled, isTrue);
    a.touch(
      1,
      phase: 'move',
      pointer: 1,
      eventMicros: 500,
      position: Offset.zero,
      contacts: {},
    );
    expect(a.count, 0);
    start(a, 1);
    for (var i = 0; i < 10; i++) {
      a.touch(
        1,
        phase: 'move',
        pointer: 1,
        eventMicros: 500 + i,
        position: Offset(i.toDouble(), 1),
        contacts: {1: Offset(i.toDouble(), 1)},
      );
    }
    final data = dump(a);
    expect(a.count, 4);
    expect(data['dropped'], 7);
    final events = data['events'] as List;
    expect(events.first['seq'], 7);
    expect(events.last['event_us'], 509);
    expect(events.last['t_us'], 10);
    a.end(1, cancelled: false);
    final count = a.count;
    a.touch(
      1,
      phase: 'move',
      pointer: 1,
      eventMicros: 800,
      position: Offset.zero,
      contacts: {},
    );
    expect(a.count, count);
  });

  test(
    'disable clears and stops all data; clear/detach bound session state',
    () {
      var now = 0;
      final a = GestureAudit(nowMicros: () => now);
      start(a, 1);
      a.setEnabled(false);
      expect(a.count, 0);
      start(a, 1);
      a.frame(buildMicros: 5, rasterMicros: 10, totalMicros: 20);
      expect(a.count, 0);
      a.setEnabled(true);
      start(a, 2);
      a.end(2, cancelled: true);
      a.frame(buildMicros: 5, rasterMicros: 10, totalMicros: 20);
      expect((dump(a)['events'] as List).last['type'], 'frame');
      final count = a.count;
      now = 400000;
      a.frame(buildMicros: 1, rasterMicros: 1, totalMicros: 1);
      expect(a.count, count + 1);
      a.detach(2);
      a.clear();
      expect(a.count, 0);
      expect(a.hasActiveGesture, isFalse);
    },
  );

  test(
    'erase operations return/rethrow unchanged without paths or content',
    () {
      final a = GestureAudit();
      var objects = 10;
      final result = a.operation(
        1,
        GestureAuditOperation.wholeErase,
        objectCount: () => objects,
        samples: 2,
        run: () {
          objects = 8;
          return true;
        },
      );
      expect(result, isTrue);
      final event = (dump(a)['events'] as List).single;
      expect(event['objects_before'], 10);
      expect(event['objects_after'], 8);
      expect(event['completed'], isTrue);
      expect(event.containsKey('xy'), isFalse);
      expect(
        () => a.operation<void>(
          1,
          GestureAuditOperation.partialErase,
          objectCount: () => objects,
          samples: 1,
          run: () => throw StateError('private notebook text'),
        ),
        throwsStateError,
      );
      expect(
        utf8.decode(a.exportBytes()),
        isNot(contains('private notebook text')),
      );
      expect((dump(a)['events'] as List).last['completed'], isFalse);
      a.setEnabled(false);
      expect(
        a.operation(
          1,
          GestureAuditOperation.partialErase,
          objectCount: () => throw StateError('must not scan'),
          samples: 2,
          run: () => 42,
        ),
        42,
      );
    },
  );
  test(
    'delayed engine frames are global and deduplicated, not gesture-labelled',
    () {
      var now = 0;
      final a = GestureAudit(nowMicros: () => now);
      start(a, 1);
      a.end(1, cancelled: false);
      now = 2000000;
      a.frame(
        buildMicros: 10,
        rasterMicros: 20,
        totalMicros: 30,
        frameNumber: 99,
        vsyncMicros: 1500,
      );
      final count = a.count;
      a.frame(
        buildMicros: 10,
        rasterMicros: 20,
        totalMicros: 30,
        frameNumber: 99,
        vsyncMicros: 1500,
      );
      expect(a.count, count);
      final event = (dump(a)['events'] as List).last;
      expect(event['scope'], 'engine-global-delayed-batch');
      expect(event.containsKey('canvas'), isFalse);
      expect(event['vsync_us'], 1500);
      expect(event['t_us'], 2000000);
    },
  );
}
