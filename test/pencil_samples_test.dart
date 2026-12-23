import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/interaction.dart';
import 'package:lightweight_notes/core/viewport.dart';
import 'package:lightweight_notes/platform/pencil_samples.dart';

Map<String, Object> response({String terminal = 'ended'}) => {
  'status': 'ok',
  'epoch': 1,
  'token': 9,
  'downMicros': 100,
  'endMicros': 300,
  'terminal': terminal,
  'estimatedPropertiesPresent': true,
  'sampleCount': 4,
  'samples': Float64List.fromList([
    20,
    40,
    100,
    .2,
    .1,
    .3,
    30,
    50,
    150,
    .4,
    .2,
    .5,
    40,
    60,
    200,
    .6,
    .3,
    .7,
    50,
    70,
    300,
    .3,
    .1,
    .8,
  ]),
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('lightweight_notes/pencil_samples');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const bridge = PencilSampleBridge();
  setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.iOS);
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(channel, null);
  });
  test('claims exact identity and preserves ordered native columns including estimated flag', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'claimStroke') {
        return {'status': 'ok', 'epoch': 1, 'token': 9};
      }
      if (call.method == 'takeStroke') return response();
      return null;
    });
    final claim = (await bridge.claim(device: 12345, downMicros: 100))!;
    expect(calls.first.arguments, {'device': 12345, 'downMicros': 100});
    final history = await bridge.take(claim, upMicros: 300);
    final points = history.toPointerSamples(
      pointer: 7,
      toLocal: (p) => p / 2 - const Offset(3, 4),
    );
    expect(points.length, 4);
    expect(history.estimatedPropertiesPresent, isTrue);
    expect(points[1].position, const Offset(12, 21));
    expect(points[1].timeStamp.inMicroseconds, 150);
    expect(points[1].pressure, .4);
    expect(points[1].tilt, .2);
    expect(points[1].orientation, .5);
    await bridge.discard(claim);
    expect(calls.last.method, 'discardStroke');
  });
  for (final count in [240, 14400]) {
    test('converts all $count samples and azimuth in one frozen-frame pass', () {
      final raw = Float64List(count * 6);
      for (var i = 0; i < count; i++) {
        final j = i * 6;
        raw[j] = i * .5;
        raw[j + 1] = 40 - i * .25;
        // Equal timestamps still represent distinct native samples.
        raw[j + 2] = 100 + (i ~/ 2) * 4167;
        raw[j + 3] = (i % 11) / 10;
        raw[j + 4] = (i % 7) / 10;
        raw[j + 5] = (i % 61 - 30) / 10;
      }
      final original = Float64List.fromList(raw);
      final history = PencilStrokeHistory(
        samples: raw,
        cancelled: false,
        estimatedPropertiesPresent: true,
      );
      for (final rotations in [(0.0, 0.0), (1.57, -.31), (-.2, 2.1)]) {
        var conversions = 0;
        final points = history.toPointerSamples(
          pointer: 19,
          toLocal: (p) {
            conversions++;
            return p / 2 - const Offset(3, 4);
          },
          capturedRotation: rotations.$1,
          currentRotation: rotations.$2,
        );
        expect(conversions, count);
        expect(points, hasLength(count));
        for (var i = 0; i < count; i++) {
          final j = i * 6;
          final point = points[i];
          expect(point.pointer, 19);
          expect(point.device, InputDevice.stylus);
          expect(point.position, Offset(raw[j] / 2 - 3, raw[j + 1] / 2 - 4));
          expect(point.timeStamp.inMicroseconds, raw[j + 2].toInt());
          expect(point.pressure, raw[j + 3]);
          expect(point.tilt, raw[j + 4]);
          // Keep subtraction and addition separate, as in the former copy pass.
          expect(point.orientation, raw[j + 5] - rotations.$1 + rotations.$2);
          expect(point.radius, 0);
        }
      }
      expect(raw, original);
    });
  }
  test('non-iOS host does not contact native history', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (_) async {
      calls++;
      return null;
    });
    expect(await bridge.claim(device: 1, downMicros: 100), isNull);
    expect(calls, 0);
  });
  test('missing bridge preserves existing host contract', () async {
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => throw MissingPluginException(),
    );
    expect(await bridge.claim(device: 1, downMicros: 100), isNull);
  });
  test(
    'unmatched native stroke is explicit, never nearest/latest substitution',
    () async {
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => {'status': 'unavailable', 'reason': 'identity_not_found'},
      );
      expect(
        bridge.claim(device: 1, downMicros: 100),
        throwsA(isA<PlatformException>()),
      );
    },
  );
  for (final invalid in [
    'token',
    'epoch',
    'count',
    'order',
    'finite',
    'pressure',
    'tilt',
    'end',
    'down',
  ]) {
    test(
      'rejects malformed $invalid without accepting a partial history',
      () async {
        final data = response();
        final points = data['samples']! as Float64List;
        switch (invalid) {
          case 'token':
            data['token'] = 10;
          case 'epoch':
            data['epoch'] = 2;
          case 'count':
            data['sampleCount'] = 3;
          case 'order':
            points[8] = 99;
          case 'finite':
            points[7] = double.nan;
          case 'pressure':
            points[9] = 1.5;
          case 'tilt':
            points[10] = -1;
          case 'end':
            data['endMicros'] = 350;
          case 'down':
            data['downMicros'] = 90;
        }
        messenger.setMockMethodCallHandler(channel, (_) async => data);
        expect(
          bridge.take(const PencilStrokeClaim(1, 9, 100), upMicros: 300),
          throwsA(anything),
        );
      },
    );
  }
  test(
    'cancelled history does not demand a fabricated final end sample',
    () async {
      final data = response(terminal: 'cancelled')..['endMicros'] = 400;
      messenger.setMockMethodCallHandler(channel, (_) async => data);
      expect(
        (await bridge.take(
          const PencilStrokeClaim(1, 9, 100),
          upMicros: 500,
        )).cancelled,
        isTrue,
      );
    },
  );
  test('full native history atomically replaces sparse preview path once', () {
    final actions = <GestureAction>[];
    final viewport = ViewportController();
    final coordinator = InteractionCoordinator(
      viewport: viewport,
      onAction: actions.add,
    );
    addTearDown(coordinator.dispose);
    addTearDown(viewport.dispose);
    PointerSample p(int t, double x) => PointerSample(
      pointer: 1,
      device: InputDevice.stylus,
      position: Offset(x, 10),
      timeStamp: Duration(microseconds: t),
      pressure: .3,
      tilt: .4,
      orientation: .5,
    );
    final complete = [p(100, 10), p(150, 15), p(200, 20), p(300, 30)];
    coordinator.handleDown(complete.first);
    coordinator.handleMove(complete[2]);
    coordinator.handleUp(complete.last, completeStylusSamples: complete);
    final commit = actions
        .where((a) => a.kind == GestureActionKind.commit)
        .single;
    expect(commit.samples.map((p) => p.timeStamp.inMicroseconds), [
      100,
      150,
      200,
      300,
    ]);
    expect(commit.samples.map((p) => p.pressure), everyElement(.3));
    expect(coordinator.hasActiveTransaction, isFalse);
    coordinator.handleUp(complete.last, completeStylusSamples: complete);
    expect(actions.where((a) => a.kind == GestureActionKind.commit).length, 1);
  });
  test('late native history cannot resurrect a cancelled stroke', () {
    final actions = <GestureAction>[];
    final viewport = ViewportController();
    final c = InteractionCoordinator(viewport: viewport, onAction: actions.add);
    addTearDown(c.dispose);
    addTearDown(viewport.dispose);
    const p = PointerSample(
      pointer: 1,
      device: InputDevice.stylus,
      position: Offset(10, 10),
      timeStamp: Duration(microseconds: 100),
    );
    c.handleDown(p);
    c.cancelAll();
    c.handleUp(p, completeStylusSamples: [p]);
    expect(actions.where((a) => a.kind == GestureActionKind.commit), isEmpty);
  });
}
