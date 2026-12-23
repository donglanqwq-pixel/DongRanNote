import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/core/models.dart' show newId;
import 'package:lightweight_notes/platform/native_sync_sdk.dart';
import 'package:lightweight_notes/platform/note_sync_keystore_identity.dart';

const _application = 'com.donglan.dongrannote.sync_fixture';

/// Test-only binding to the SDK's public host-scope C API. The application
/// receives its Apple scope from the native engine host, never creates it here.
class _EngineScope {
  _EngineScope(DynamicLibrary sdk) {
    final crt = DynamicLibrary.open('ucrtbase.dll');
    final allocate = crt
        .lookupFunction<
          Pointer<Void> Function(IntPtr, IntPtr),
          Pointer<Void> Function(int, int)
        >('calloc');
    final free = crt
        .lookupFunction<
          Void Function(Pointer<Void>),
          void Function(Pointer<Void>)
        >('free');
    final output = allocate(1, sizeOf<Uint64>()).cast<Uint64>();
    if (output == nullptr) {
      throw StateError('Cannot allocate test scope output');
    }
    try {
      final create = sdk
          .lookupFunction<
            Int32 Function(Pointer<Uint64>),
            int Function(Pointer<Uint64>)
          >('gs_engine_owner_create');
      final status = create(output);
      if (status != 0) throw GlobalSendNativeException(status);
      id = output.value;
    } finally {
      free(output.cast<Void>());
    }
    _close = sdk.lookupFunction<Int32 Function(Uint64), int Function(int)>(
      'gs_engine_owner_close',
    );
  }
  late final int id;
  late final int Function(int) _close;
  bool _closed = false;
  void close() {
    if (_closed) return;
    final status = _close(id);
    if (status != 0) throw GlobalSendNativeException(status);
    _closed = true;
  }
}

Map<String, bool> _exercise(
  String dll,
  String root,
  String run, {
  bool scoped = false,
}) {
  final sdk = GlobalSendNative.open(dll),
      now = DateTime.now().millisecondsSinceEpoch;
  final issuerId = 'issuer-$run', installation = 'note-$run';
  NativeKeyStoreIdentity? issuer;
  NoteSyncKeyStoreIdentity? owner;
  _EngineScope? scope;
  NativeBatchStore? store;
  var attemptedClient = false;
  try {
    issuer = sdk.createKeyStoreIdentity(
      applicationId: _application,
      installationId: issuerId,
      notBeforeMs: now - 60000,
      notAfterMs: now + 86400000,
    );
    final publicIssuer = utf8.encode(issuer.publicKeyPem);
    if (scoped) scope = _EngineScope(DynamicLibrary.open(dll));
    NativeCenterOptions options(Uint8List certificate, {String? app}) =>
        NativeCenterOptions(
          origin: 'https://127.0.0.1:1',
          instanceId: 'isolated-identity-owner',
          issuerPublicKeyPem: publicIssuer,
          installationId: installation,
          applicationId: app ?? _application,
          certificatePem: certificate,
          caPem: scoped ? utf8.encode(issuer!.certificatePem) : Uint8List(0),
          windowsTrust: !scoped,
        );
    attemptedClient = true;
    owner = NoteSyncKeyStoreIdentity.create(
      sdk: sdk,
      applicationId: _application,
      installationId: installation,
      certificateNotBeforeMs: now - 60000,
      certificateNotAfterMs: now + 86400000,
      statePath: '$root/identity-state',
      options: (certificate) => options(certificate),
      engineOwnerScope: scope?.id,
    );
    final scopeForwarded = owner.engineOwnerScope == scope?.id;
    final notEnrolled = !owner.center.state().hasRegistration;
    final message = Uint8List.fromList([1, 2, 3, 4]);
    final original = owner.sign(message);
    if (scoped) {
      Directory('$root/custody').createSync();
      store = sdk.openBatchStore(
        NativeBatchOptions(
          databasePath: '$root/scoped-journal.sqlite',
          privateAttachmentRoot: '$root/custody',
          applicationId: _application,
          spaceId: 'library',
          replicaId: 'original-replica',
          maxRecordBytes: 1024 * 1024,
          maxAttachmentBytes: 1024 * 1024,
        ),
        engineOwnerScope: scope!.id,
      );
      store.submit(
        batchId: 'original-batch',
        payload: message,
        targets: ['original-target'],
      );
      store.close();
      store = null;
    }
    owner.close();
    owner = null;
    scope?.close();
    if (scoped) scope = _EngineScope(DynamicLibrary.open(dll));
    owner = NoteSyncKeyStoreIdentity.open(
      sdk: sdk,
      applicationId: _application,
      installationId: installation,
      statePath: '$root/identity-state',
      options: (certificate) => options(certificate),
      engineOwnerScope: scope?.id,
    );
    final sameKey = listEquals(original, owner.sign(message));
    var scopedJournalReopened = true;
    if (scoped) {
      store = sdk.openBatchStore(
        NativeBatchOptions(
          databasePath: '$root/scoped-journal.sqlite',
          privateAttachmentRoot: '$root/custody',
          applicationId: _application,
          spaceId: 'library',
          replicaId: 'original-replica',
          maxRecordBytes: 1024 * 1024,
          maxAttachmentBytes: 1024 * 1024,
        ),
        engineOwnerScope: scope!.id,
      );
      scopedJournalReopened =
          store.progress('original-batch', 'original-target') != null;
      store.close();
      store = null;
    }
    owner.close();
    owner = null;
    var mismatchRejected = false;
    try {
      owner = NoteSyncKeyStoreIdentity.open(
        sdk: sdk,
        applicationId: _application,
        installationId: installation,
        statePath: '$root/mismatch-state',
        options: (certificate) =>
            options(certificate, app: 'wrong-application'),
        engineOwnerScope: scope?.id,
      );
    } on StateError {
      mismatchRejected = true;
    }
    final preserved = sdk.openKeyStoreIdentity(
      applicationId: _application,
      installationId: installation,
    );
    final keyPreservedAfterFailure = listEquals(
      original,
      preserved.sign(message),
    );
    preserved.close();
    var certificateMismatchRejected = false;
    try {
      owner = NoteSyncKeyStoreIdentity.open(
        sdk: sdk,
        applicationId: _application,
        installationId: installation,
        statePath: '$root/wrong-certificate-state',
        options: (_) => options(utf8.encode(issuer!.certificatePem)),
        engineOwnerScope: scope?.id,
      );
    } on StateError {
      certificateMismatchRejected = true;
    }
    var missingRejected = false;
    try {
      owner = NoteSyncKeyStoreIdentity.open(
        sdk: sdk,
        applicationId: _application,
        installationId: 'absent-$run',
        statePath: '$root/missing-state',
        options: (certificate) => options(certificate),
        engineOwnerScope: scope?.id,
      );
    } on GlobalSendNativeException {
      missingRejected = true;
    }
    return {
      'notEnrolled': notEnrolled,
      'sameKeyAfterReopen': sameKey,
      'mismatchRejected': mismatchRejected,
      'failurePreservesKey': keyPreservedAfterFailure,
      'missingRejected': missingRejected,
      'certificateMismatchRejected': certificateMismatchRejected,
      'scopeForwarded': scopeForwarded,
      'scopedJournalReopened': scopedJournalReopened,
    };
  } finally {
    owner?.close();
    store?.close();
    scope?.close();
    if (attemptedClient) {
      final key = sdk.openKeyStoreIdentity(
        applicationId: _application,
        installationId: installation,
      );
      try {
        key.delete();
      } finally {
        key.close();
      }
    }
    if (issuer != null) {
      try {
        issuer.delete();
      } finally {
        issuer.close();
      }
    }
  }
}

void main() {
  for (final scoped in [false, true]) {
    test(
      'native identity pairs key and center without automatic enrollment or replacement (scoped: $scoped)',
      () async {
        final root = await (await Directory('build').create(recursive: true))
            .createTemp('note-sync-windows-identity-');
        final run = newId('isolated');
        await File('${root.path}/test-identities.json').writeAsString(
          jsonEncode({
            'applicationId': _application,
            'installations': ['issuer-$run', 'note-$run'],
          }),
          encoding: utf8,
          flush: true,
        );
        final dll = File(
          'third_party/globalsend_sdk/windows/globalsend_sdk.dll',
        ).absolute.path;
        final results = await Isolate.run(
          () => _exercise(dll, root.absolute.path, run, scoped: scoped),
        );
        expect(results.values, everyElement(isTrue), reason: '$results');
        await root.delete(recursive: true);
      },
      skip: !Platform.isWindows,
    );
  }
}
