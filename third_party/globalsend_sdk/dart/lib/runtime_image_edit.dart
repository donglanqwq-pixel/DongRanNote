import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'runtime_object_turn.dart' show newObjectNonce;

const imageEditMaxBytes = 32 * 1024 * 1024;

final class ImageEditPeer {
  const ImageEditPeer({
    required this.deviceId,
    required this.applicationId,
    required this.installationId,
  });
  final String deviceId, applicationId, installationId;
  @override
  bool operator ==(Object other) =>
      other is ImageEditPeer &&
      other.deviceId == deviceId &&
      other.applicationId == applicationId &&
      other.installationId == installationId;
  @override
  int get hashCode => Object.hash(deviceId, applicationId, installationId);
}

enum ImageEditKind { editImage, pickPage }

enum ImageEditCommand { undo, redo }

enum ImageEditException implements Exception {
  busy,
  expired,
  invalid,
  tooLarge,
  unavailable,
  cancelled,
}

// One fixed header and, only for image/result, the encoded PNG. No journal,
// document IDs, filenames or tool-specific representation on this channel.
enum _Op {
  edit,
  pick,
  status,
  image,
  undo,
  redo,
  ack,
  cancel,
  waiting,
  ready,
  editing,
  result,
  delivered,
  cancelled,
  busy,
}

final class _Packet {
  const _Packet(
    this.id,
    this.op, {
    this.sequence = 0,
    this.flags = 0,
    this.png,
  });
  final String id;
  final _Op op;
  final int sequence, flags;
  final Uint8List? png;

  static const _header = 39; // v1, op, flags, sequence (u32 BE), 32-byte id
  static final _validId = RegExp(r'^[0-9a-f]{32}$');

  Uint8List encode() {
    final data = Uint8List(_header + (png?.length ?? 0));
    data[0] = 1;
    data[1] = op.index;
    data[2] = flags;
    ByteData.sublistView(data).setUint32(3, sequence);
    data.setAll(7, id.codeUnits);
    if (png != null) data.setAll(_header, png!);
    return data;
  }

  factory _Packet.read(Uint8List data) {
    if (data.length < _header || data[0] != 1 || data[1] >= _Op.values.length) {
      throw ImageEditException.invalid;
    }
    final op = _Op.values[data[1]];
    final id = ascii.decode(Uint8List.sublistView(data, 7, _header));
    if (!_validId.hasMatch(id)) throw ImageEditException.invalid;
    Uint8List? png;
    if (op == _Op.image || op == _Op.result) {
      png = Uint8List.sublistView(data, _header);
      _checkPng(png);
    } else if (data.length != _header) {
      throw ImageEditException.invalid;
    }
    return _Packet(
      id,
      op,
      flags: data[2],
      sequence: ByteData.sublistView(data).getUint32(3),
      png: png,
    );
  }
}

// Validate bounds and file type here. The consuming app must decode the image
// before acknowledging it; this check alone is not a receipt.
void _checkPng(Uint8List bytes) {
  if (bytes.length > imageEditMaxBytes) throw ImageEditException.tooLarge;
  final data = ByteData.sublistView(bytes);
  if (bytes.length < 33 ||
      data.getUint32(0) != 0x89504e47 ||
      data.getUint32(4) != 0x0d0a1a0a ||
      data.getUint32(8) != 13 ||
      data.getUint32(12) != 0x49484452 ||
      data.getUint32(16) == 0 ||
      data.getUint32(20) == 0) {
    throw ImageEditException.invalid;
  }
}

/// An editor invitation. Confirmation happens before any source pixels arrive.
/// A page picker never receives an image or discloses the notebook catalog.
final class ImageEditRequest {
  ImageEditRequest._(this._owner, this.id, this.peer, this.kind) {
    _deadline = Timer(const Duration(seconds: 90), cancel);
  }
  final ImageEditEndpoint _owner;
  final String id;
  final ImageEditPeer peer;
  final ImageEditKind kind;
  final _ended = Completer<void>();
  late Timer _deadline;
  Timer? _idle;
  bool _accepted = false, _delivered = false;
  Completer<Uint8List?>? _source;
  Uint8List? _result;
  int _sequence = 0;
  bool _lastApplied = false;
  _Op? _lastCommand;
  bool Function()? _canUndo, _canRedo;
  bool Function(ImageEditCommand)? _apply;

  bool get active => !_ended.isCompleted;
  Future<void> get ended => _ended.future;

  void _requireActive() {
    if (!active || !_owner.authorized(peer)) {
      cancel();
      throw ImageEditException.expired;
    }
  }

  Future<Uint8List?> accept() async {
    _requireActive();
    if (_accepted) throw StateError('Invitation already accepted');
    _accepted = true;
    _deadline.cancel();
    _deadline = Timer(const Duration(minutes: 15), cancel);
    if (kind == ImageEditKind.pickPage) return null;
    _source = Completer<Uint8List?>();
    return _source!.future;
  }

  /// Attach only the live editor's history, not the notebook's global actions.
  void setHistory({
    required bool Function() canUndo,
    required bool Function() canRedo,
    required bool Function(ImageEditCommand) apply,
  }) {
    _requireActive();
    if (!_accepted || _source != null || _result != null)
      throw ImageEditException.invalid;
    _canUndo = canUndo;
    _canRedo = canRedo;
    _apply = apply;
  }

  /// The app retains its editor until the requester has decoded this image.
  /// Do not mutate [png] until this future completes.
  Future<void> finish(Uint8List png) async {
    _requireActive();
    if (!_accepted || _source != null || _result != null)
      throw ImageEditException.invalid;
    _checkPng(png);
    _result = png;
    await ended;
    if (!_delivered) throw ImageEditException.cancelled;
  }

  void cancel() => _end(false);

  void _end(bool delivered) {
    if (!active) return;
    _deadline.cancel();
    _idle?.cancel();
    _source?.completeError(ImageEditException.cancelled);
    _source = null;
    _result = null;
    _canUndo = _canRedo = null;
    _apply = null;
    _delivered = delivered;
    _owner._completed(this);
    _ended.complete();
  }

  _Packet _receive(_Packet packet) {
    _requireActive();
    _idle?.cancel();
    _idle = Timer(const Duration(seconds: 60), cancel);
    if (packet.op == _Op.cancel) {
      cancel();
      return _Packet(id, _Op.cancelled);
    }
    if (packet.op == _Op.ack) {
      if (_result == null) throw ImageEditException.invalid;
      _end(true);
      return _Packet(id, _Op.delivered);
    }
    if (_result != null) return _Packet(id, _Op.result, png: _result);
    if (packet.op == _Op.image) {
      if (!_accepted || kind != ImageEditKind.editImage)
        throw ImageEditException.invalid;
      // Replaying an upload never replaces an editor that is already open.
      _source?.complete(packet.png!);
      _source = null;
    }
    if (!_accepted) return _Packet(id, _Op.waiting);
    if (_source != null) return _Packet(id, _Op.ready);
    var applied = false;
    if (packet.op == _Op.undo || packet.op == _Op.redo) {
      if (packet.sequence == _sequence + 1) {
        _sequence = packet.sequence;
        _lastCommand = packet.op;
        _lastApplied = false;
        final undo = packet.op == _Op.undo;
        if ((undo ? _canUndo : _canRedo)?.call() == true) {
          _lastApplied =
              _apply?.call(
                undo ? ImageEditCommand.undo : ImageEditCommand.redo,
              ) ??
              false;
        }
      } else if (packet.sequence != _sequence || packet.op != _lastCommand) {
        throw ImageEditException.invalid;
      }
      applied = _lastApplied;
    }
    final flags =
        (_canUndo?.call() == true ? 1 : 0) |
        (_canRedo?.call() == true ? 2 : 0) |
        (applied ? 4 : 0);
    return _Packet(id, _Op.editing, sequence: _sequence, flags: flags);
  }
}

/// Internal endpoint behind the authenticated native turn. One active request
/// and one terminal receipt (no bytes) suffice even if the final reply is lost.
final class ImageEditEndpoint {
  ImageEditEndpoint({required this.isAllowed, required this.onRequest});
  final bool Function(ImageEditPeer) isAllowed;
  final Future<void> Function(ImageEditRequest) onRequest;
  ImageEditRequest? _current;
  ({String id, ImageEditPeer peer, _Op status})? _last;
  bool _closed = false;

  bool authorized(ImageEditPeer peer) {
    if (_closed) return false;
    try {
      return isAllowed(peer);
    } catch (_) {
      return false;
    }
  }

  void recheck() {
    final request = _current;
    if (request != null && !authorized(request.peer)) request.cancel();
  }

  void close() {
    _closed = true;
    _current?.cancel();
    _last = null;
  }

  void _completed(ImageEditRequest request) {
    if (_current != request) return;
    _last = (
      id: request.id,
      peer: request.peer,
      status: request._delivered ? _Op.delivered : _Op.cancelled,
    );
    _current = null;
  }

  Uint8List receive(ImageEditPeer peer, Uint8List input) {
    recheck();
    if (!authorized(peer)) throw ImageEditException.expired;
    final packet = _Packet.read(input);
    final last = _last;
    if (last != null && last.id == packet.id && last.peer == peer) {
      return _Packet(packet.id, last.status).encode();
    }
    var request = _current;
    if (request == null) {
      if (packet.op != _Op.edit && packet.op != _Op.pick) {
        return _Packet(packet.id, _Op.cancelled).encode();
      }
      final created = ImageEditRequest._(
        this,
        packet.id,
        peer,
        packet.op == _Op.edit
            ? ImageEditKind.editImage
            : ImageEditKind.pickPage,
      );
      request = _current = created;
      // Return the network worker to the existing listener before presenting UI.
      unawaited(
        Future<void>(() async {
          try {
            if (created.active && authorized(peer)) await onRequest(created);
          } catch (_) {
            // A dismissed or failed editor must release the one live invitation.
          } finally {
            created.cancel();
          }
        }),
      );
    }
    if (request.peer != peer || request.id != packet.id) {
      return _Packet(packet.id, _Op.busy).encode();
    }
    if (packet.op.index > _Op.cancel.index) throw ImageEditException.invalid;
    return request._receive(packet).encode();
  }
}

enum ImageEditPhase { waiting, sending, editing, receiving }

typedef ImageEditState = ({
  ImageEditPhase phase,
  bool canUndo,
  bool canRedo,
  bool? commandApplied,
});

/// Only while the user has an open invitation. Commands wake the same loop;
/// there is no second connection racing a status read, or any idle service.
final class ImageEditClient {
  ImageEditClient({required this.exchange, required this.isCurrent});
  final Future<Uint8List> Function(Uint8List request) exchange;
  final bool Function() isCurrent;
  final _id = newObjectNonce();
  Completer<void>? _wakeup;
  ImageEditCommand? _command;
  bool _started = false, _cancelled = false, _ended = false;
  bool _undo = false, _redo = false;

  void _wake() {
    _wakeup?.complete();
    _wakeup = null;
  }

  void cancel() {
    _cancelled = true;
    _wake();
  }

  bool command(ImageEditCommand command) {
    if (_ended ||
        _cancelled ||
        _command != null ||
        !(command == ImageEditCommand.undo ? _undo : _redo))
      return false;
    _command = command;
    _wake();
    return true;
  }

  void _check() {
    if (_cancelled) throw ImageEditException.cancelled;
    if (!isCurrent()) throw ImageEditException.expired;
  }

  Future<_Packet> _contact(Uint8List request) async {
    _check();
    final Uint8List response;
    try {
      response = await exchange(request);
    } catch (error) {
      // Never dial again after the transport rejected the peer or the frame.
      if (error != ImageEditException.unavailable) _ended = true;
      rethrow;
    }
    _check();
    final packet = _Packet.read(response);
    if (packet.id != _id) throw ImageEditException.invalid;
    return packet;
  }

  Future<_Packet> _send(_Op op, {int sequence = 0, Uint8List? png}) async {
    final request = _Packet(_id, op, sequence: sequence, png: png).encode();
    try {
      return await _contact(request);
    } on ImageEditException catch (error) {
      if (error != ImageEditException.unavailable ||
          op == _Op.edit ||
          op == _Op.pick)
        rethrow;
      // A lost reply need not mean the source was lost. Never re-enter the
      // editor or read the original a second time.
      if (op == _Op.image) {
        final status = await _contact(_Packet(_id, _Op.status).encode());
        if (status.op != _Op.ready) return status;
      }
      // Reuse the exact ID and command sequence. _contact rechecks the owner.
      return _contact(request);
    }
  }

  /// Omit [source] to request a page. It is never invoked before approval.
  /// [verify] must decode the actual PNG or throw before we signal delivery.
  Future<Uint8List> run({
    Future<Uint8List> Function()? source,
    required Future<void> Function(Uint8List png) verify,
    required void Function(ImageEditState state) onState,
  }) async {
    if (_started) throw StateError('Image edit session already started');
    _started = true;
    var sent = false, accepted = false, sequence = 0, commandInFlight = false;
    void report(ImageEditPhase phase, {int flags = 0, bool? applied}) {
      _undo = flags & 1 != 0;
      _redo = flags & 2 != 0;
      onState((
        phase: phase,
        canUndo: _undo,
        canRedo: _redo,
        commandApplied: applied,
      ));
    }

    try {
      report(ImageEditPhase.waiting);
      var reply = await _send(source == null ? _Op.pick : _Op.edit);
      while (true) {
        _check();
        switch (reply.op) {
          case _Op.busy:
            _ended = true;
            throw ImageEditException.busy;
          case _Op.cancelled:
            _ended = true;
            throw ImageEditException.cancelled;
          case _Op.waiting:
            break;
          case _Op.ready:
            if (source == null || sent) throw ImageEditException.invalid;
            report(ImageEditPhase.sending);
            final png = await source();
            _checkPng(png);
            sent = true;
            reply = await _send(_Op.image, png: png);
            continue;
          case _Op.editing:
            if (reply.sequence != sequence || (source != null && !sent)) {
              throw ImageEditException.invalid;
            }
            accepted = true;
            if (commandInFlight) _command = null;
            report(
              ImageEditPhase.editing,
              flags: reply.flags,
              applied: commandInFlight ? reply.flags & 4 != 0 : null,
            );
            commandInFlight = false;
          case _Op.result:
            if (source != null && !sent) throw ImageEditException.invalid;
            report(ImageEditPhase.receiving);
            await verify(reply.png!);
            _check();
            try {
              final receipt = await _send(_Op.ack);
              if (receipt.op != _Op.delivered) throw ImageEditException.expired;
            } on ImageEditException catch (error) {
              // Note may already have closed its editor. Losing the reply to
              // our receipt must not discard the only decoded copy in GS.
              if (error != ImageEditException.unavailable) rethrow;
              _check();
            }
            _ended = true;
            return reply.png!;
          default:
            throw ImageEditException.invalid;
        }
        if (!_cancelled && _command == null) {
          _wakeup = Completer<void>();
          final timer = Timer(
            Duration(milliseconds: accepted ? 2000 : 900),
            _wake,
          );
          try {
            await _wakeup!.future;
          } finally {
            timer.cancel();
          }
        }
        final action = _command;
        if (action == null) {
          reply = await _send(_Op.status);
        } else {
          _undo = _redo = false;
          commandInFlight = true;
          reply = await _send(
            action == ImageEditCommand.undo ? _Op.undo : _Op.redo,
            sequence: ++sequence,
          );
        }
      }
    } finally {
      if (!_ended && isCurrent()) {
        try {
          await exchange(_Packet(_id, _Op.cancel).encode());
        } catch (_) {
          // Offline: the editor's idle deadline releases its temporary result.
        }
      }
      _ended = true;
    }
  }
}
