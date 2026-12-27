import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/platform/legacy_sync_cleanup.dart';

const app = 'com.donglan.dongrannote';
const attachment = 'gs-attachment-0123456789abcdef0123456789abcdef';

void main() {
  late Directory fixture;
  late Directory provider;

  setUp(() async {
    fixture = await (await Directory('build').create(recursive: true))
        .createTemp('legacy-sync-upgrade-');
    provider = await Directory(
      '${fixture.path}/Library/Application Support/'
      'lightweight_notes_v1',
    ).create(recursive: true);
  });
  tearDown(() async => fixture.delete(recursive: true));

  Future<File> write(String relative, [String text = 'retained']) async {
    final file = File('${provider.path}/$relative');
    await file.parent.create(recursive: true);
    return file.writeAsString(text, flush: true);
  }

  test(
    'upgrade removes known legacy data, retaining notes and identities',
    () async {
      final deleted = <File>[];
      for (final installation in [app, '$app.sync_123_abc']) {
        final root = 'sync-sdk-v1/$installation';
        for (final name in [
          'journal.sqlite',
          'journal.sqlite-wal',
          'journal.sqlite-shm',
          'journal.sqlite-journal',
          'targets.json',
          'managed-peers.json',
          'managed-peers.json.stage',
          'targets-stage_123_abc.json',
          'attachments/$attachment/body',
          'attachments/$attachment/body.part',
          'attachments/$attachment/slot.lock',
          'attachments/$attachment/pull-8-${'a' * 64}.part',
          'staging/attachment-stage_123_abc',
          'export-staging/export-stage_123_abc',
        ]) {
          deleted.add(await write('$root/$name', 'obsolete'));
        }
      }
      final preserved = <File>[];
      for (final name in [
        'index.json',
        'index.previous.json',
        'blobs/local-note',
        'snapshots/backup',
        'sync-sdk-v1/$app/profile.json',
        'sync-sdk-v1/$app/profile.lock',
        'sync-sdk-v1/$app/identity-state',
        'sync-sdk-v1/$app/identity-state.lock',
        'sync-sdk-v1/$app.active',
        'sync-sdk-v1/$app.active.lock',
        'sync-sdk-v1/$app.sync_123_abc/profile.json',
        'sync-sdk-v1/$app.sync_123_abc/identity-state',
        'sync-sdk-v1/$app/file-delivery-v1/journal.sqlite',
        'sync-sdk-v1/$app/file-delivery-v1/attachments/$attachment/body',
        'sync-sdk-v1/$app/unknown.txt',
        'sync-sdk-v1/$app/attachments/$attachment/unknown.bin',
        'sync-sdk-v1/$app/attachments/user-import/body',
        'sync-sdk-v1/$app/staging/my-note',
        'sync-sdk-v1/$app.export/journal.sqlite',
        'sync-sdk-v1/other.application/journal.sqlite',
      ]) {
        preserved.add(await write(name));
      }
      final result = await cleanupLegacySyncStorage(provider.path);
      expect(result.incomplete, isFalse);
      expect(result.removedFiles, deleted.length);
      expect(result.releasedBytes, deleted.length * 'obsolete'.length);
      for (final file in deleted) {
        expect(await file.exists(), isFalse);
      }
      for (final file in preserved) {
        expect(await file.readAsString(), 'retained', reason: file.path);
      }
      final repeated = await cleanupLegacySyncStorage(provider.path);
      expect(repeated.removedFiles, 0);
      expect(repeated.releasedBytes, 0);
      expect(repeated.incomplete, isFalse);
    },
  );

  test(
    'unknown or failed entry does not stop independent cleanup; retry works',
    () async {
      final blocked = await Directory(
        '${provider.path}/sync-sdk-v1/$app/'
        'journal.sqlite',
      ).create(recursive: true);
      await File('${blocked.path}/unrecognized').writeAsString('keep');
      final other = await write('sync-sdk-v1/$app.sync_123_abc/journal.sqlite');
      final result = await cleanupLegacySyncStorage(provider.path);
      expect(result.incomplete, isTrue);
      expect(await blocked.exists(), isTrue);
      expect(await other.exists(), isFalse);
      await blocked.delete(recursive: true);
      final retried = await write('sync-sdk-v1/$app/journal.sqlite');
      expect(
        (await cleanupLegacySyncStorage(provider.path)).incomplete,
        isFalse,
      );
      expect(await retried.exists(), isFalse);
    },
  );

  test('no legacy directory creates no files', () async {
    expect((await cleanupLegacySyncStorage(provider.path)).removedFiles, 0);
    expect(await provider.list().isEmpty, isTrue);
  });

  test(
    'large journal is unlinked without reading or copying its body',
    () async {
      final file = await write('sync-sdk-v1/$app/journal.sqlite', '');
      final handle = await file.open(mode: FileMode.write);
      await handle.truncate(8 * 1024 * 1024);
      await handle.close();
      final result = await cleanupLegacySyncStorage(provider.path);
      expect(result.releasedBytes, 8 * 1024 * 1024);
      expect(await file.exists(), isFalse);
      expect(await file.parent.list().isEmpty, isTrue);
    },
  );

  test(
    'descendant links and linked provider roots are never followed',
    () async {
      final external = await Directory('${fixture.path}/outside').create();
      final externalBody = await File('${external.path}/body')
          .writeAsString('keep');
      final sdk = await Directory(
        '${provider.path}/sync-sdk-v1/$app/attachments',
      ).create(recursive: true);
      final link = Link('${sdk.path}/$attachment');
      try {
        await link.create(external.absolute.path);
      } on FileSystemException catch (error) {
        if (Platform.isWindows && error.osError?.errorCode == 1314) {
          markTestSkipped('Windows link creation requires Developer Mode');
          return;
        }
        rethrow;
      }
      expect(
        (await cleanupLegacySyncStorage(provider.path)).incomplete,
        isTrue,
      );
      expect(await externalBody.readAsString(), 'keep');
      expect(await Link(link.path).exists(), isTrue);
      final linkedRoot = Link('${fixture.path}/linked-provider');
      await linkedRoot.create(provider.absolute.path);
      final journal = await write('sync-sdk-v1/$app/journal.sqlite');
      expect(
        (await cleanupLegacySyncStorage(linkedRoot.path)).incomplete,
        isTrue,
      );
      expect(await journal.exists(), isTrue);
    },
  );

  test(
    'canonicalizes sandbox ancestor aliases and stays inside provider',
    () async {
      final documents = await Directory('${fixture.path}/Documents').create();
      final untouched = await File('${documents.path}/journal.sqlite')
          .writeAsString('user document');
      final journal = await write('sync-sdk-v1/$app/journal.sqlite');
      final alias = Link('${fixture.path}/sandbox-alias');
      try {
        await alias.create(Directory('${fixture.path}/Library').absolute.path);
      } on FileSystemException catch (error) {
        if (Platform.isWindows && error.osError?.errorCode == 1314) {
          markTestSkipped('Windows link creation requires Developer Mode');
          return;
        }
        rethrow;
      }
      final aliased = '${alias.path}/Application Support/lightweight_notes_v1';
      expect((await cleanupLegacySyncStorage(aliased)).incomplete, isFalse);
      expect(await journal.exists(), isFalse);
      expect(await untouched.readAsString(), 'user document');
    },
  );
}
