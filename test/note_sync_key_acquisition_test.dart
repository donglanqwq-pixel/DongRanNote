import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/platform/native_sync_sdk.dart';
import 'package:lightweight_notes/platform/note_sync_keystore_identity.dart';

void main() {
  test('reopening a pending profile keeps the exact original owner', () {
    final original = Object();
    var opens = 0;
    final result = acquireNoteInstallationKey<Object>(
      open: () {
        opens++;
        return original;
      },
      createIfMissing: () => fail('must not replace the stored key'),
    );
    expect(result, same(original));
    expect(opens, 1);
  });

  test(
    'only explicit absence on an unprepared installation allows creation',
    () {
      Object absent() => throw const GlobalSendNativeException(13);
      expect(
        () => acquireNoteInstallationKey(open: absent),
        throwsA(isA<NoteSyncIdentityError>()),
      );
      final created = Object();
      expect(
        acquireNoteInstallationKey(
          open: absent,
          createIfMissing: () => created,
        ),
        same(created),
      );
      expect(
        () => acquireNoteInstallationKey<Object>(
          open: () => throw const GlobalSendNativeException(8),
          createIfMissing: () => fail('busy is not absence'),
        ),
        throwsA(isA<GlobalSendNativeException>()),
      );
    },
  );

  test('a failed key lookup never falls through to key creation', () {
    expect(
      () => acquireNoteInstallationKey<Object>(
        open: () => throw const GlobalSendNativeException(20),
        createIfMissing: () => fail('recovery is not absence'),
      ),
      throwsA(
        isA<NoteSyncIdentityError>().having(
          (e) => e.message,
          'stage',
          contains('读取 20'),
        ),
      ),
    );
  });

  test('recovers the published owner once after an uncertain create', () {
    final published = Object();
    var opens = 0;
    var creates = 0;
    final recovered = acquireNoteInstallationKey<Object>(
      open: () {
        if (++opens == 1) throw const GlobalSendNativeException(13);
        return published;
      },
      createIfMissing: () {
        creates++;
        throw const GlobalSendNativeException(20);
      },
    );
    expect(recovered, same(published));
    expect(opens, 2);
    expect(creates, 1);
  });

  test('an incomplete reservation never triggers a second create', () {
    var opens = 0;
    var creates = 0;
    expect(
      () => acquireNoteInstallationKey<Object>(
        open: () {
          if (++opens == 1) throw const GlobalSendNativeException(13);
          throw const GlobalSendNativeException(20);
        },
        createIfMissing: () {
          creates++;
          throw const GlobalSendNativeException(20);
        },
      ),
      throwsA(isA<NoteSyncIdentityError>()),
    );
    expect(opens, 2);
    expect(creates, 1);
  });

  test('creation failure identifies the phase without retrying creation', () {
    var attempts = 0;
    expect(
      () => acquireNoteInstallationKey<Object>(
        open: () => throw const GlobalSendNativeException(13),
        createIfMissing: () {
          attempts++;
          throw const GlobalSendNativeException(20);
        },
      ),
      throwsA(
        isA<NoteSyncIdentityError>().having(
          (e) => e.message,
          'stage',
          contains('创建 20'),
        ),
      ),
    );
    expect(attempts, 1);
  });
}
