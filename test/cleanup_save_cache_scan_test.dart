import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/derived_cache.dart';
import 'package:lightweight_notes/data/idle_page_scope.dart';
import 'package:lightweight_notes/platform/derived_cache_io.dart';

class _ObservedDirectory implements Directory {
  _ObservedDirectory(this.delegate);
  final Directory delegate;
  int stats = 0;
  void Function()? onStat;
  @override
  String get path => delegate.path;
  @override
  Directory get absolute => delegate.absolute;
  @override
  Future<Directory> create({bool recursive = false}) async {
    await delegate.create(recursive: recursive);
    return this;
  }

  @override
  Stream<FileSystemEntity> list({
    bool recursive = false,
    bool followLinks = true,
  }) async* {
    await for (final entity in delegate.list(
      recursive: recursive,
      followLinks: followLinks,
    )) {
      yield entity is File ? _ObservedFile(entity, this) : entity;
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ObservedFile implements File {
  _ObservedFile(this.delegate, this.directory);
  final File delegate;
  final _ObservedDirectory directory;
  @override
  String get path => delegate.path;
  @override
  Future<FileStat> stat() async {
    final result = await delegate.stat();
    directory.stats++;
    directory.onStat?.call();
    return result;
  }

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) =>
      delegate.delete(recursive: recursive);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late Directory root;
  setUp(() async {
    root = await Directory('build/tool-temp/cleanup-save-cache-scan')
        .create(recursive: true);
    root = await root.createTemp('case-');
  });
  tearDown(() async => root.delete(recursive: true));

  Future<_ObservedDirectory> seed({bool full = false}) async {
    for (var i = 0; i < 20; i++) {
      final file = await File('${root.path}/$i.entry')
          .open(mode: FileMode.write);
      await file.truncate(full ? derivedCacheMaxBytes : 1);
      await file.close();
    }
    return _ObservedDirectory(root);
  }

  test('revoked idle scan stops at the current stat and releases the queue', () async {
    final dir = await seed();
    final cache = FileDerivedCache(dir);
    var active = true;
    dir.onStat = () {
      if (dir.stats == 3) active = false;
    };
    await withIdlePagePriority(
      () => cache.put('new', 'v', Uint8List.fromList([7])),
      () => active,
    );
    final cancelledStats = dir.stats;
    expect(await cache.containsVersion('new', 'v'), isFalse);
    dir.onStat = null;
    await cache.put('new', 'v', Uint8List.fromList([7]));
    expect(await cache.get('new', 'v'), [7]);
    await cache.close();
    print(
      'cancel after third stat: scanned=$cancelledStats of 20; foreground=readable',
    );
    expect(cancelledStats, 3);
  });

  test('full initial prefetch stops as soon as the scanned lower bound exceeds cap', () async {
    final dir = await seed(full: true);
    final cache = FileDerivedCache(dir);
    var stops = 0;
    await withIdlePagePriority(
      () => cache.put('new', 'v', Uint8List.fromList([7])),
      () => true,
      stopPrefetch: () {
        stops++;
        return true;
      },
    );
    final scanned = dir.stats;
    expect(await cache.containsVersion('new', 'v'), isFalse);
    expect(
      (await root.list().toList())
          .where((e) => e.path.endsWith('.entry'))
          .length,
      20,
    );
    expect(stops, 1);
    await cache.close();
    print('full prefetch: scanned=$scanned of 20; evictions=0');
    expect(scanned, 1);
  });
}
