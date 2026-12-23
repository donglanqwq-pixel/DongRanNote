import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/ui/library_background.dart';

class _Store extends MemoryKeyValueStore {
  final reads = <String, int>{};
  final delayed = <String, Completer<void>>{};
  @override
  Future<Uint8List?> read(String key) async {
    reads.update(key, (n) => n + 1, ifAbsent: () => 1);
    await delayed[key]?.future;
    return super.read(key);
  }
}

class _Picker extends FilePicker {
  final pending = Completer<FilePickerResult?>();
  int calls = 0;
  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = false,
    int compressionQuality = 0,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) {
    calls++;
    expectSync(type, FileType.image);
    expectSync(withData, isTrue);
    expectSync(allowMultiple, isFalse);
    return pending.future;
  }
}

Uint8List _png(int width, int height, [int red = 30]) {
  final image = img.Image(width: width, height: height);
  img.fill(image, color: img.ColorRgb8(red, 40, 90));
  return Uint8List.fromList(img.encodePng(image));
}

Future<void> _wait(WidgetTester tester, bool Function() condition) async {
  for (var i = 0; i < 160 && !condition(); i++) {
    await tester.pump(const Duration(milliseconds: 20));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
  }
  expect(condition(), isTrue);
}

Widget _host(LibraryRepository repo, {Widget? child}) => MaterialApp(
  home: MediaQuery(
    data: MediaQueryData(size: const Size(390, 844), devicePixelRatio: 3),
    child: Scaffold(
      body:
          child ??
          LibraryBackground(
            repository: repo,
            child: const Center(child: Text('Library')),
          ),
    ),
  ),
);

Future<void> _choose(
  WidgetTester tester,
  _Picker picker, {
  bool selected = false,
}) async {
  await tester.tap(find.text(selected ? '自定义' : '冬日窗边'));
  await tester.pumpAndSettle();
  await tester.tap(find.text(selected ? '更换图片' : '选择图片').last);
  await _wait(tester, () => picker.calls == 1);
}

const _currentKey = ValueKey('library-background-current');
typedef _Pixel = ({int r, int g, int b});

Future<GlobalKey> _mountMotion(
  WidgetTester tester,
  LibraryRepository repo,
) async {
  final capture = GlobalKey();
  tester.view.physicalSize = const Size(320, 240);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(scaffoldBackgroundColor: Colors.white),
      home: MediaQuery(
        data: MediaQueryData(size: const Size(320, 240)),
        child: RepaintBoundary(
          key: capture,
          child: LibraryBackground(
            repository: repo,
            child: const SizedBox.expand(),
          ),
        ),
      ),
    ),
  );
  return capture;
}

Future<void> _waitCurrent(WidgetTester tester, Uint8List? expected) async {
  bool ready() {
    final subtree = find.byKey(_currentKey);
    final images = find.descendant(of: subtree, matching: find.byType(Image));
    return expected == null
        ? images.evaluate().isEmpty &&
              find
                  .descendant(of: subtree, matching: find.byType(ColoredBox))
                  .evaluate()
                  .isNotEmpty
        : images.evaluate().length == 1 &&
              listEquals(
                (tester.widget<Image>(images).image as dynamic).bytes
                    as Uint8List,
                expected,
              );
  }

  // Let reads and decoding finish without advancing the transition clock.
  for (var attempt = 0; attempt < 160 && !ready(); attempt++) {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
  }
  expect(ready(), isTrue);
  await tester.pump();
}

Future<_Pixel> _motionFrame(
  WidgetTester tester,
  GlobalKey key,
  String name,
) async => (await tester.runAsync(() async {
  final boundary =
      key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final raster = await boundary.toImage(pixelRatio: 1);
  try {
    final rgba = (await raster.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    final image = img.Image.fromBytes(
      width: raster.width,
      height: raster.height,
      bytes: rgba.buffer,
      bytesOffset: rgba.offsetInBytes,
      numChannels: 4,
    );
    final file = File(
      'artifacts/reports/verification/library-background-20261117/motion/$name.jpg',
    );
    await file.parent.create(recursive: true);
    await file.writeAsBytes(img.encodeJpg(image, quality: 85));
    final pixel = image.getPixel(image.width ~/ 2, image.height ~/ 2);
    return (r: pixel.r.toInt(), g: pixel.g.toInt(), b: pixel.b.toInt());
  } finally {
    raster.dispose();
  }
}))!;

Future<List<_Pixel>> _motionFrames(
  WidgetTester tester,
  GlobalKey capture,
  String prefix,
) async {
  final frames = <_Pixel>[];
  for (final elapsed in [0, 55, 110, 165, 220]) {
    if (elapsed != 0) await tester.pump(const Duration(milliseconds: 55));
    frames.add(await _motionFrame(tester, capture, '$prefix-${elapsed}ms'));
  }
  return frames;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FilePicker.platform = _Picker();

  testWidgets(
    'replacement 220ms frames never expose the scaffold under opaque images',
    (tester) async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final a = _png(12, 10, 20), b = _png(14, 10, 200);
      await repo.setLibraryBackground(a);
      final capture = await _mountMotion(tester, repo);
      await _waitCurrent(tester, a);
      await tester.pump(const Duration(milliseconds: 220));
      final start = await _motionFrame(tester, capture, 'replace-before');
      await repo.setLibraryBackground(b);
      await _waitCurrent(tester, b);
      final frames = await _motionFrames(tester, capture, 'replace');
      expect(start, (r: 20, g: 40, b: 90));
      expect(frames.last, (r: 200, g: 40, b: 90));
      expect(frames[2].r, inExclusiveRange(start.r, frames.last.r));
      for (var i = 0; i < frames.length; i++) {
        expect(
          frames[i].g,
          closeTo(40, 1),
          reason: '${i * 55}ms must not reveal white base',
        );
        expect(
          frames[i].b,
          closeTo(90, 1),
          reason: '${i * 55}ms must not reveal white base',
        );
      }
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'removal 220ms frames fade continuously to the theme background',
    (tester) async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final a = _png(12, 10, 20);
      await repo.setLibraryBackground(a);
      final capture = await _mountMotion(tester, repo);
      await _waitCurrent(tester, a);
      await tester.pump(const Duration(milliseconds: 220));
      await repo.setLibraryBackground(null);
      await _waitCurrent(tester, null);
      final frames = await _motionFrames(tester, capture, 'remove');
      for (var i = 0; i < frames.length; i++) {
        expect(frames[i].r, closeTo(20 + (255 - 20) * i / 4, 2));
        expect(frames[i].g, closeTo(40 + (255 - 40) * i / 4, 2));
        expect(frames[i].b, closeTo(90 + (255 - 90) * i / 4, 2));
      }
      expect(frames[2].r, inExclusiveRange(frames.first.r, frames.last.r));
      expect(frames.last, (r: 255, g: 255, b: 255));
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('rapid A B C frames remain covered and finish on newest image', (
    tester,
  ) async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final a = _png(12, 10, 20), b = _png(14, 10, 110), c = _png(16, 10, 200);
    await repo.setLibraryBackground(a);
    final capture = await _mountMotion(tester, repo);
    await _waitCurrent(tester, a);
    await tester.pump(const Duration(milliseconds: 220));
    await repo.setLibraryBackground(b);
    await _waitCurrent(tester, b);
    await tester.pump(const Duration(milliseconds: 55));
    final before = await _motionFrame(tester, capture, 'rapid-b-55ms');
    await repo.setLibraryBackground(c);
    await _waitCurrent(tester, c);
    final frames = await _motionFrames(tester, capture, 'rapid-c');
    expect(frames.last, (r: 200, g: 40, b: 90));
    expect(before.r, isNot(frames.last.r));
    expect(
      frames.first.r,
      closeTo(before.r, 1),
      reason: 'new target continues the currently visible mixture',
    );
    for (final pixel in [before, ...frames]) {
      expect(
        pixel.g,
        closeTo(40, 1),
        reason: 'rapid replacements must remain opaque',
      );
      expect(pixel.b, closeTo(90, 1));
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('animated input stays on its first decoded frame', (
    tester,
  ) async {
    final animation = img.Image(width: 12, height: 10);
    img.fill(animation, color: img.ColorRgb8(240, 20, 40));
    animation.frameDuration = 50;
    final second = img.Image(width: 12, height: 10);
    img.fill(second, color: img.ColorRgb8(10, 30, 220));
    second.frameDuration = 50;
    animation.addFrame(second);
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    await repo.setLibraryBackground(
      Uint8List.fromList(img.encodeGif(animation)),
    );
    await tester.pumpWidget(_host(repo));
    await _wait(
      tester,
      () =>
          find.byType(RawImage).evaluate().isNotEmpty &&
          tester.widget<RawImage>(find.byType(RawImage)).image != null,
    );
    final first = tester.widget<RawImage>(find.byType(RawImage)).image!;
    await tester.pump(const Duration(seconds: 2));
    expect(tester.widget<RawImage>(find.byType(RawImage)).image, same(first));
    expect(tester.binding.hasScheduledFrame, isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('chosen image persists across reopening and can be removed', (
    tester,
  ) async {
    final store = MemoryKeyValueStore();
    final repo = await LibraryRepository.open(store: store);
    final previous = FilePicker.platform;
    final picker = _Picker();
    FilePicker.platform = picker;
    addTearDown(() => FilePicker.platform = previous);
    final states = <bool>[];
    await tester.pumpWidget(
      _host(
        repo,
        child: LibraryBackgroundSetting(
          repository: repo,
          onBusyChanged: states.add,
        ),
      ),
    );
    await _choose(tester, picker);
    final bytes = _png(22, 31);
    picker.pending.complete(
      FilePickerResult([
        PlatformFile(name: 'chosen.png', size: bytes.length, bytes: bytes),
      ]),
    );
    await _wait(tester, () => states.last == false);
    final id = repo.settings[libraryBackgroundSettingKey] as String;
    expect(await repo.readAsset(id), bytes);
    expect(states, [true, false]);
    await tester.pumpWidget(const SizedBox());
    final reopened = await LibraryRepository.open(store: store);
    expect(reopened.settings[libraryBackgroundSettingKey], id);
    expect(await reopened.readAsset(id), bytes);
    states.clear();
    await tester.pumpWidget(
      _host(
        reopened,
        child: LibraryBackgroundSetting(
          repository: reopened,
          onBusyChanged: states.add,
        ),
      ),
    );
    await tester.tap(find.text('自定义'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('移除背景'));
    await _wait(tester, () => states.isNotEmpty && states.last == false);
    expect(reopened.settings[libraryBackgroundSettingKey], isNull);
    expect(states, [true, false]);
    final afterRemoval = await LibraryRepository.open(store: store);
    expect(afterRemoval.settings[libraryBackgroundSettingKey], isNull);
    expect(
      afterRemoval.settings.containsKey(libraryBackgroundSettingKey),
      isTrue,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('恢复默认背景'));
    await _wait(tester, () => states.length == 4 && states.last == false);
    expect(reopened.settings.containsKey(libraryBackgroundSettingKey), isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'commit failure retains original reference and bytes and releases busy',
    (tester) async {
      final store = MemoryKeyValueStore();
      final repo = await LibraryRepository.open(store: store);
      final original = _png(23, 32);
      await repo.setLibraryBackground(original);
      final id = repo.settings[libraryBackgroundSettingKey] as String;
      final previous = FilePicker.platform;
      final picker = _Picker();
      FilePicker.platform = picker;
      addTearDown(() => FilePicker.platform = previous);
      final states = <bool>[];
      await tester.pumpWidget(
        _host(
          repo,
          child: LibraryBackgroundSetting(
            repository: repo,
            onBusyChanged: states.add,
          ),
        ),
      );
      await _choose(tester, picker, selected: true);
      store.failNextCommit = true;
      final replacement = _png(19, 21, 200);
      picker.pending.complete(
        FilePickerResult([
          PlatformFile(
            name: 'replacement.png',
            size: replacement.length,
            bytes: replacement,
          ),
        ]),
      );
      await _wait(tester, () => states.last == false);
      expect(states, [true, false]);
      expect(repo.settings[libraryBackgroundSettingKey], id);
      expect(await repo.readAsset(id), original);
      final reopened = await LibraryRepository.open(store: store);
      expect(reopened.settings[libraryBackgroundSettingKey], id);
      expect(await reopened.readAsset(id), original);
      expect(find.textContaining('背景图片未更改'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'background reads once per identity and does not intercept input',
    (tester) async {
      final store = _Store();
      final repo = await LibraryRepository.open(store: store);
      await repo.setLibraryBackground(_png(120, 80));
      final id = repo.settings[libraryBackgroundSettingKey] as String;
      var taps = 0;
      Widget host() => _host(
        repo,
        child: LibraryBackground(
          repository: repo,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => taps++,
            child: const Center(child: Text('Library')),
          ),
        ),
      );
      await tester.pumpWidget(host());
      await _wait(tester, () => find.byType(Image).evaluate().isNotEmpty);
      final count = store.reads['asset/$id'];
      await repo.saveSettings({'unrelated': true});
      await tester.pumpWidget(host());
      await tester.pump(const Duration(milliseconds: 250));
      expect(store.reads['asset/$id'], count);
      await tester.tap(find.text('Library'));
      expect(taps, 1);
      final image = tester.widget<Image>(find.byType(Image));
      expect(image.alignment, Alignment.topCenter);
      expect(image.fit, BoxFit.cover);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('long image decode is bounded in both axes without upsampling', (
    tester,
  ) async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    await repo.setLibraryBackground(_png(8, 6000));
    await tester.pumpWidget(_host(repo));
    await _wait(tester, () => find.byType(Image).evaluate().isNotEmpty);
    await _wait(
      tester,
      () => tester.widget<RawImage>(find.byType(RawImage)).image != null,
    );
    final decoded = tester.widget<RawImage>(find.byType(RawImage)).image!;
    expect(decoded.width, lessThanOrEqualTo(8));
    expect(decoded.height, 2048);
    final currentOpacity = find.ancestor(
      of: find.byKey(_currentKey),
      matching: find.byType(Opacity),
    );
    // The decoded first frame starts the existing 220 ms wallpaper fade.
    // A scheduled animation frame here is expected, not animated-image work.
    expect(tester.widget<Opacity>(currentOpacity).opacity, lessThan(1));
    expect(tester.binding.hasScheduledFrame, isTrue);
    await tester.pump(const Duration(milliseconds: 250));
    expect(tester.widget<Opacity>(currentOpacity).opacity, 1);
    expect(tester.binding.hasScheduledFrame, isFalse);
    await tester.pump(const Duration(seconds: 1));
    expect(tester.widget<RawImage>(find.byType(RawImage)).image, same(decoded));
    expect(tester.binding.hasScheduledFrame, isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'late load cannot replace the latest picture and failures retain it',
    (tester) async {
      final store = _Store();
      final repo = await LibraryRepository.open(store: store);
      final first = _png(14, 10, 10), latest = _png(16, 12, 200);
      await repo.setLibraryBackground(first);
      final firstId = repo.settings[libraryBackgroundSettingKey] as String;
      final gate = Completer<void>();
      store.delayed['asset/$firstId'] = gate;
      await tester.pumpWidget(_host(repo));
      await repo.setLibraryBackground(latest);
      await _wait(tester, () => find.byType(Image).evaluate().isNotEmpty);
      gate.complete();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump();
      Image image() => tester.widget<Image>(find.byType(Image));
      Uint8List bytes() => (image().image as dynamic).bytes as Uint8List;
      expect(bytes(), latest);
      await repo.setLibraryBackground(Uint8List.fromList([1, 2, 3]));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump(const Duration(milliseconds: 250));
      expect(bytes(), latest);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'picker cancellation writes nothing and busy prevents duplicate picking',
    (tester) async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final previous = FilePicker.platform;
      final picker = _Picker();
      FilePicker.platform = picker;
      addTearDown(() => FilePicker.platform = previous);
      final states = <bool>[];
      await tester.pumpWidget(
        _host(
          repo,
          child: LibraryBackgroundSetting(
            repository: repo,
            onBusyChanged: states.add,
          ),
        ),
      );
      await _choose(tester, picker);
      await tester.pump();
      expect(
        find.byKey(const ValueKey('library-background-progress')),
        findsOneWidget,
      );
      await tester.tap(find.text('冬日窗边'), warnIfMissed: false);
      await tester.pump(const Duration(milliseconds: 220));
      expect(picker.calls, 1);
      picker.pending.complete(null);
      await _wait(tester, () => states.last == false);
      expect(states, [true, false]);
      expect(repo.settings[libraryBackgroundSettingKey], isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('invalid selection leaves the existing setting unchanged', (
    tester,
  ) async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    await repo.setLibraryBackground(_png(20, 30));
    final id = repo.settings[libraryBackgroundSettingKey];
    final previous = FilePicker.platform;
    final picker = _Picker();
    FilePicker.platform = picker;
    addTearDown(() => FilePicker.platform = previous);
    await tester.pumpWidget(
      _host(repo, child: LibraryBackgroundSetting(repository: repo)),
    );
    await _choose(tester, picker, selected: true);
    picker.pending.complete(
      FilePickerResult([
        PlatformFile(
          name: 'broken.png',
          size: 3,
          bytes: Uint8List.fromList([1, 2, 3]),
        ),
      ]),
    );
    await _wait(
      tester,
      () => find.textContaining('背景图片未更改').evaluate().isNotEmpty,
    );
    expect(repo.settings[libraryBackgroundSettingKey], id);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('replacement restore while picking discards the selected image', (
    tester,
  ) async {
    final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
    final backup = (await tester.runAsync(() => repo.exportBackup()))!;
    final previous = FilePicker.platform;
    final picker = _Picker();
    FilePicker.platform = picker;
    addTearDown(() => FilePicker.platform = previous);
    final states = <bool>[];
    await tester.pumpWidget(
      _host(
        repo,
        child: LibraryBackgroundSetting(
          repository: repo,
          onBusyChanged: states.add,
        ),
      ),
    );
    await _choose(tester, picker);
    await tester.runAsync(() => repo.restoreBackup(backup, replace: true));
    final bytes = _png(20, 30);
    picker.pending.complete(
      FilePickerResult([
        PlatformFile(name: 'late.png', size: bytes.length, bytes: bytes),
      ]),
    );
    await _wait(tester, () => states.last == false);
    expect(repo.settings[libraryBackgroundSettingKey], isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
