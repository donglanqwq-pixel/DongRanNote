/// Direct, in-memory image editing. The receiver owns the editor and its
/// history. Neither peer opens a notebook space or writes a transfer journal.
library;

import 'dart:ffi' show DynamicLibrary;
import 'dart:typed_data';
import 'dart:convert';

import 'globalsend_native.dart'
    show GlobalSendNativeException, NativeCallStatus;
import 'runtime_image_edit.dart';
import 'runtime_object_turn.dart';

export 'runtime_image_edit.dart'
    show
        ImageEditPeer,
        ImageEditKind,
        ImageEditCommand,
        ImageEditRequest,
        ImageEditClient,
        ImageEditState,
        ImageEditPhase,
        ImageEditException,
        imageEditMaxBytes;

const _space = 'globalsend.image-edit.v1';

// The first turn is produced by the local SDK from the verified TLS member,
// not from the other application's request. No caller-supplied identity.
ImageEditPeer? _member(Uint8List input, String groupId) {
  var offset = 0;
  final fields = ByteData.sublistView(input);
  String next() {
    final size = fields.getUint32(offset);
    offset += 4;
    if (size < 1 || size > 128 || offset + size > input.length) {
      throw const FormatException('Invalid image editor identity');
    }
    final value = utf8.decode(
      Uint8List.sublistView(input, offset, offset + size),
    );
    offset += size;
    return value;
  }

  if (groupId.isEmpty || next() != groupId) return null;
  final peer = ImageEditPeer(
    deviceId: next(),
    applicationId: next(),
    installationId: next(),
  );
  return offset == input.length ? peer : null;
}

Uint8List _decision(bool ok) => Uint8List(1)..[0] = ok ? 1 : 0;

/// Bind once on the editor's business isolate, alongside its existing listener.
/// [isAllowed] must match the current personal group and exact approved app
/// installation. It never grants permission to synchronize a notebook.
final class ImageEditHost {
  static bool isSupported(DynamicLibrary library) =>
      library.providesSymbol('gs_image_edit_turn_bind');

  ImageEditHost.bind({
    required DynamicLibrary library,
    required int storeHandle,
    required String groupId,
    required bool Function(ImageEditPeer) isAllowed,
    required Future<void> Function(ImageEditRequest) onRequest,
  }) : _endpoint = ImageEditEndpoint(
         isAllowed: isAllowed,
         onRequest: onRequest,
       ) {
    ImageEditPeer? member;
    _bridge = ObjectTurnBridge.imageEdit(
      library,
      storeHandle,
      (input) async {
        final peer = member;
        if (peer == null) {
          final verified = _member(input, groupId);
          if (verified == null || !_endpoint.authorized(verified))
            return _decision(false);
          member = verified;
          return _decision(true);
        }
        member = null;
        return _endpoint.receive(peer, input);
      },
      receiver: true,
      onEnded: (_) {
        member = null;
      },
    );
  }

  final ImageEditEndpoint _endpoint;
  late final ObjectTurnBridge _bridge;

  /// Call when the signed-in user's authorized devices change.
  void recheck() => _endpoint.recheck();

  /// Call before changing group, signing out or releasing the borrowed store.
  void close() {
    _endpoint.close();
    _bridge.close();
  }
}

/// One short contact. [send] runs on the host's network worker and must keep
/// the original directory page, store and center alive until the worker exits.
/// The caller owns group membership, exact installation selection and revocation.
Future<Uint8List> exchangeImageEdit({
  required DynamicLibrary library,
  required int storeHandle,
  required String groupId,
  required String localReplicaId,
  required String peerReplicaId,
  required ImageEditPeer peer,
  required Uint8List request,
  required bool Function() isCurrent,
  required Future<void> Function(int round, Uint8List opening) send,
}) async {
  if (!isCurrent()) throw ImageEditException.expired;
  final opening = objectOpening(_space, localReplicaId, peerReplicaId);
  var approved = false;
  var sent = false;
  Uint8List? response;
  final bridge = ObjectTurnBridge.imageEdit(
    library,
    storeHandle,
    (input) async {
      if (!approved) {
        approved = _member(input, groupId) == peer && isCurrent();
        return _decision(approved);
      }
      if (!isCurrent()) throw ImageEditException.expired;
      if (!sent && input.isEmpty) {
        sent = true;
        return request;
      }
      if (!sent || response != null || input.isEmpty)
        throw ImageEditException.invalid;
      response = input;
      return Uint8List(0);
    },
    receiver: false,
    onEnded: (success) {
      if (!success) {
        approved = sent = false;
        response = null;
      }
    },
  );
  try {
    await send(bridge.imageEditRound, opening);
    if (!isCurrent()) throw ImageEditException.expired;
    return response ?? (throw ImageEditException.invalid);
  } on GlobalSendNativeException catch (error) {
    if (error.callStatus == NativeCallStatus.networkError ||
        error.callStatus == NativeCallStatus.deadlineExceeded) {
      throw ImageEditException.unavailable;
    }
    rethrow;
  } finally {
    bridge.close();
  }
}
