/// Object exchange over a dedicated, authorized native syncBatch space.
/// One serialized owner per pair. No queue of business payloads or paths.
library;

import 'dart:async';
import 'dart:ffi' show DynamicLibrary;
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;

import 'runtime_object_baseline.dart';
import 'runtime_object_turn.dart';

part 'runtime_object_wire.dart';

typedef RuntimeObjectChange = ({
  String? previous,
  String version,
  Uint8List bytes,
});
typedef _Json = Map<String, dynamic>;

class RuntimeObjectInventory {
  RuntimeObjectInventory({
    required Map<String, String> versions,
    Map<String, Set<String>> dependencies = const {},
    Map<String, _Json> descriptors = const {},
    Set<String> removed = const {},
    Map<String, String> groups = const {},
  }) : versions = Map.unmodifiable(versions),
       dependencies = Map.unmodifiable({
         for (final e in dependencies.entries)
           e.key: Set<String>.unmodifiable(e.value),
       }),
       descriptors = Map.unmodifiable({
         for (final e in descriptors.entries)
           e.key: Map<String, dynamic>.unmodifiable(e.value),
       }),
       removed = Set.unmodifiable(removed),
       groups = Map.unmodifiable(groups) {
    if (removed.any(versions.containsKey) ||
        versions.values.any((v) => !_version.hasMatch(v)) ||
        dependencies.values.any((deps) => !deps.every(versions.containsKey))) {
      throw ArgumentError('Expected an internally consistent object snapshot');
    }
  }
  final Map<String, String> versions, groups;
  final Map<String, Set<String>> dependencies;
  final Map<String, _Json> descriptors;

  /// Explicit tombstones only. An absent key never authorizes a deletion.
  final Set<String> removed;
}

class RuntimeObjectTransaction {
  RuntimeObjectTransaction._(
    this.id,
    this.changes,
    this.removed,
    this.descriptors,
    this.expectedVersions,
  );
  final String id;
  final Map<String, RuntimeObjectChange> changes;
  final Map<String, String> removed;
  final Map<String, Map<String, dynamic>> descriptors;

  /// Recheck these versions under the application's write lock. Includes
  /// unchanged dependencies and objects for which no bytes were requested.
  /// A null value means the key must still be absent.
  final Map<String, String?> expectedVersions;
}

final _version = RegExp(r'^[0-9a-f]{64}$');
String _nonce() => List.generate(
  16,
  (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
).join();
final _random = Random.secure();
String _identity(Object value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

/// The adapter must commit the immutable transaction identifier with the
/// application changes. An empty conflict set means durable application.
class RuntimeObjectSession {
  RuntimeObjectSession({
    required Directory directory,
    required this.library,
    required String instanceId,
    required String groupId,
    required String applicationId,
    required this.spaceId,
    required String localDeviceId,
    required String localInstallationId,
    required this.localReplicaId,
    required String peerDeviceId,
    required String peerInstallationId,
    required this.peerReplicaId,
    required this.inventory,
    required this.read,
    required this.apply,
    required this.wasApplied,
    this.maxTransactionBytes = 128 * 1024 * 1024,
  }) {
    final owner = [instanceId, groupId, applicationId, spaceId];
    final here = [localDeviceId, localInstallationId, localReplicaId],
        there = [peerDeviceId, peerInstallationId, peerReplicaId];
    if ([...owner, ...here, ...there].any((s) => s.isEmpty) ||
        localReplicaId == peerReplicaId ||
        localInstallationId == peerInstallationId ||
        maxTransactionBytes < 1 ||
        maxTransactionBytes > 128 * 1024 * 1024)
      throw ArgumentError('Invalid object session');
    _sending = _identity([owner, here, there]);
    _receiving = _identity([owner, there, here]);
    directory.createSync(recursive: true);
    _store = ObjectBaselineStore(
      library,
      '${directory.path}/pair-$_sending.sqlite',
      _sending,
    );
    try {
      final state = _store.load();
      _base = state.confirmed;
      _received = state.received;
      if (state.pending != null) {
        _pending = _Proposal.recover(
          _sending,
          jsonDecode(state.pending!)['proof'] as List,
        );
      }
    } catch (_) {
      _store.close();
      rethrow;
    }
  }
  final String spaceId, localReplicaId, peerReplicaId;
  final int maxTransactionBytes;
  final Future<RuntimeObjectInventory> Function() inventory;
  final Future<Uint8List> Function(String key, String expectedVersion) read;
  final Future<Set<String>> Function(RuntimeObjectTransaction transaction)
  apply;
  final Future<bool> Function(String transactionId) wasApplied;
  final DynamicLibrary library;
  late final String _sending, _receiving;
  late final ObjectBaselineStore _store;
  late final Map<String, String> _base;
  _Proposal? _pending;
  String? _received;
  final _conflicts = <String>{};
  Set<String> get conflicts => Set.unmodifiable(_conflicts);
  Object? _error;
  Object? get lastError => _error;
  ObjectTurnBridge? _bridge;
  (int, int)? _binding;
  void Function()? _changed;
  _Round? _active;
  bool _closed = false;
  int _completed = 0;
  Future<void>? _dial;
  Future<Uint8List>? _executing;
  bool get busy => _active != null || _dial != null;

  void _live() {
    if (_closed) throw StateError('Object session closed');
  }

  /// Attach to a round held by the network worker. Do not block this isolate
  /// on a synchronous native send: it owns both directions' business callbacks.
  void bind({
    required int storeHandle,
    required int round,
    void Function()? onChanged,
  }) {
    _live();
    _changed = onChanged;
    if (_binding == (storeHandle, round)) return;
    if (busy) throw StateError('End active exchange before rebinding');
    _bridge?.close();
    _binding = null;
    _bridge = ObjectTurnBridge(
      library,
      storeHandle,
      round,
      _step,
      onEnded: _end,
    );
    _binding = (storeHandle, round);
  }

  /// One invocation runs both directions. The passive side does not need to
  /// make a second connection to return its changes.
  Future<void> synchronize(
    Future<void> Function(Uint8List opening) dial,
  ) async {
    _live();
    if (_bridge == null) throw StateError('Bind the object round first');
    while (_dial != null) {
      await _dial;
    }
    _live();
    final future = _synchronize(dial);
    _dial = future;
    try {
      await future;
    } finally {
      if (identical(future, _dial)) _dial = null;
      if (!_closed) _changed?.call();
    }
  }

  Future<void> _synchronize(Future<void> Function(Uint8List) dial) async {
    final before = _completed;
    // Prefer one opener when two devices wake together. The other can still
    // initiate independently if only its copy changed.
    final wasIdle = _active == null;
    if (localReplicaId.compareTo(peerReplicaId) > 0 && wasIdle) {
      await Future<void>.delayed(const Duration(milliseconds: 120));
    }
    _live();
    final active = _active;
    if (active != null) await active.done.future;
    _live();
    // Only a round started after this wake includes the latest changes.
    if (wasIdle && _completed != before) return;
    final atDial = _completed;
    try {
      await dial(_opening(spaceId, localReplicaId, peerReplicaId));
      final running = _active;
      if (running != null) await running.done.future;
      if (_completed == atDial)
        throw _error ?? StateError('No completed object round');
    } catch (e) {
      _error ??= e;
      rethrow;
    }
  }

  Future<Uint8List> _step(Uint8List input) async {
    _live();
    if (_active == null) {
      _active = _Round(this, input.isEmpty);
      _error = null;
      _changed?.call();
    }
    try {
      final work = _active!.step(input);
      _executing = work;
      return await work;
    } catch (e) {
      _error = e;
      rethrow;
    } finally {
      _executing = null;
    }
  }

  void _end(bool success) {
    final current = _active;
    _active = null;
    if (success && current?.complete == true) {
      _completed++;
    } else if (!_closed) {
      _error ??= StateError('Object exchange interrupted');
    }
    current?.done.complete();
    if (!_closed) _changed?.call();
  }

  /// In-process adapter for isolated integration tests. It performs no dial.
  Future<void> exchangeWith(RuntimeObjectSession peer) async {
    _live();
    peer._live();
    if (busy ||
        peer.busy ||
        _sending != peer._receiving ||
        _bridge != null ||
        peer._bridge != null) {
      throw StateError('Expected two idle matching unbound sessions');
    }
    var success = false;
    try {
      var from = this;
      var input = Uint8List(0);
      do {
        input = await from._step(input);
        from = identical(from, this) ? peer : this;
      } while (input.isNotEmpty);
      success = _active!.complete && peer._active!.complete;
      if (!success) throw StateError('Premature end of exchange');
    } finally {
      _end(success);
      peer._end(success);
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    final bridge = _bridge;
    bridge?.close();
    _bridge = null;
    _changed = null;
    try {
      if (bridge != null) {
        await bridge.drained;
      } else {
        await _executing;
      }
    } finally {
      if (_active != null) _end(false);
      _store.close();
    }
  }

  void _commit({
    required _Proposal? pending,
    String? received,
    _Proposal? agreed,
  }) {
    _live();
    final changes = <String, String?>{
      if (agreed != null)
        for (final s in agreed.specs)
          if (_base[s.key] != s.version) s.key: s.version,
    };
    final last = received ?? _received;
    _store.commit(
      changes,
      pending: pending == null ? null : jsonEncode({'proof': pending.proof}),
      received: last,
    );
    _received = last;
    _pending = pending;
    for (final e in changes.entries) {
      if (e.value == null) {
        _base.remove(e.key);
      } else {
        _base[e.key] = e.value!;
      }
    }
  }

  /// Called before any version comparison. The peer may have edited again
  /// after publication. Only evidence for the exact transaction can advance it.
  Future<String?> _verifyPrevious(_Json hello) async {
    if (hello['scope'] != _receiving)
      throw const FormatException('Wrong object pair');
    final raw = hello['pending'];
    if (raw == null) return null;
    final tx = _Proposal.recover(_receiving, raw as List);
    if (_received == tx.id) return tx.id;
    if (!await wasApplied(tx.id)) return null;
    _commit(pending: _pending, received: tx.id, agreed: tx);
    return tx.id;
  }

  void _settlePrevious(_Json reply) {
    final tx = _pending;
    if (!reply.containsKey('receipt') ||
        (reply['receipt'] != null && reply['receipt'] != tx?.id)) {
      throw const FormatException('Incorrect prior receipt');
    }
    if (tx != null)
      _commit(pending: null, agreed: reply['receipt'] == tx.id ? tx : null);
  }
}

// A round belongs to one connection. Once the opening proofs have both
// been checked, there is one sender and at most one real transaction at a
// time. The second direction snapshots only after the first has finished.
class _Round {
  _Round(this.owner, this.initiator);
  final RuntimeObjectSession owner;
  final bool initiator;
  final done = Completer<void>();
  bool complete = false;
  Future<Uint8List> Function(Uint8List)? _next;
  Iterator<_Proposal>? _plans;
  _Proposal? _incoming;
  final _bodies = <String, Uint8List>{};
  int _bytes = 0;
  int _index = -1;

  _Json _hello() => {
    'scope': owner._sending,
    if (owner._pending != null) 'pending': owner._pending!.proof,
  };

  Future<Uint8List> step(Uint8List input) async {
    owner._live();
    if (complete) throw const FormatException('Unexpected message after end');
    if (_next != null) return _next!(input);
    if (initiator) {
      _next = _startSending;
      return _control(_hello());
    }
    final proof = await owner._verifyPrevious(_parse(input));
    _next = _startReceiving;
    return _control({..._hello(), 'receipt': proof});
  }

  Future<Uint8List> _startSending(Uint8List input) async {
    final hello = _parse(input);
    final proof = await owner._verifyPrevious(hello);
    owner._settlePrevious(hello);
    owner._conflicts.clear();
    return _offerNext({'receipt': proof});
  }

  Future<Uint8List> _startReceiving(Uint8List input) async {
    final start = _parse(input);
    owner._settlePrevious(start);
    owner._conflicts.clear();
    return _receivePlan(start);
  }

  Future<Uint8List> _offerNext([_Json fields = const {}]) async {
    _plans ??= _planChanges(owner, await owner.inventory()).iterator;
    if (!_plans!.moveNext()) {
      if (initiator) {
        _next = _accept;
      } else {
        complete = true;
      }
      return _control({...fields, 'end': true});
    }
    final tx = _plans!.current;
    final message = _control({...fields, 'id': tx.id, 'plan': tx.json});
    owner._commit(pending: tx);
    _next = _answer;
    _index = -1;
    _bytes = 0;
    return message;
  }

  Future<Uint8List> _answer(Uint8List input) async {
    final answer = _parse(input);
    final tx = owner._pending!;
    if (answer['id'] != tx.id) throw const FormatException('Wrong transaction');
    if (answer.containsKey('get')) {
      final index = answer['get'] as int;
      if (index <= _index ||
          index >= tx.specs.length ||
          tx.specs[index].version == null) {
        throw const FormatException('Invalid object request');
      }
      _index = index;
      final spec = tx.specs[index];
      final bytes = await owner.read(spec.key, spec.version!);
      _bytes += bytes.length;
      if (_bytes > owner.maxTransactionBytes ||
          sha256.convert(bytes).toString() != spec.version) {
        throw StateError('Source changed or transaction exceeded budget');
      }
      // A transport zero length closes the turn. Encode the empty object as
      // one marker and all other bodies as their original, unwrapped bytes.
      return bytes.isEmpty ? Uint8List(1) : bytes;
    }
    if (answer['applied'] == true) {
      owner._commit(pending: null, agreed: tx);
    } else {
      final rejected = (answer['conflict'] as List).cast<String>();
      if (rejected.isEmpty || !rejected.every(tx.index.containsKey)) {
        throw const FormatException('Invalid object conflict');
      }
      owner._conflicts.addAll(rejected);
      owner._commit(pending: null);
    }
    return _offerNext();
  }

  Future<Uint8List> _accept(Uint8List input) => _receivePlan(_parse(input));

  Future<Uint8List> _receivePlan(_Json message) async {
    if (message['end'] == true) {
      if (!initiator) return _offerNext();
      complete = true;
      return Uint8List(0);
    }
    final tx = _Proposal.parse(
      owner._receiving,
      message['plan'] as List,
      message['id'] as String,
    );
    _incoming = tx;
    final local = await owner.inventory();
    final conflicts = tx.conflicts(local, owner._base);
    if (conflicts.isNotEmpty) return _finish(conflicts);
    _index = -1;
    _bytes = 0;
    _local = local;
    return _requestNext();
  }

  RuntimeObjectInventory? _local;
  Future<Uint8List> _requestNext() async {
    final tx = _incoming!;
    while (++_index < tx.specs.length) {
      final spec = tx.specs[_index];
      if (spec.version == null || _local!.versions[spec.key] == spec.version)
        continue;
      _next = _body;
      return _control({'id': tx.id, 'get': _index});
    }
    return _publish();
  }

  Future<Uint8List> _body(Uint8List bytes) async {
    final spec = _incoming!.specs[_index];
    if (bytes.length == 1 && bytes[0] == 0 && spec.version == _emptyVersion) {
      bytes = Uint8List(0);
    }
    _bytes += bytes.length;
    if (_bytes > owner.maxTransactionBytes ||
        sha256.convert(bytes).toString() != spec.version) {
      throw const FormatException(
        'Incorrect object version or transaction size',
      );
    }
    _bodies[spec.key] = bytes;
    return _requestNext();
  }

  Future<Uint8List> _publish() async {
    final tx = _incoming!;
    final now = await owner.inventory();
    final conflicts = tx.conflicts(now, owner._base);
    final changes = <String, RuntimeObjectChange>{};
    final removed = <String, String>{};
    final descriptors = <String, _Json>{};
    final expected = <String, String?>{};
    for (final spec in tx.specs) {
      final key = spec.key;
      expected[key] = now.versions[key];
      for (final dep in spec.dependencies.keys) {
        expected[dep] = now.versions[dep];
      }
      if (now.versions[key] == spec.version) continue;
      if (spec.version == null) {
        removed[key] = spec.previous!;
      } else if (!_bodies.containsKey(key)) {
        conflicts.add(key);
      } else {
        changes[key] = (
          previous: spec.previous,
          version: spec.version!,
          bytes: _bodies[key]!,
        );
        if (spec.descriptor != null) descriptors[key] = spec.descriptor!;
      }
    }
    if (conflicts.isNotEmpty) return _finish(conflicts);
    if (changes.isNotEmpty || removed.isNotEmpty) {
      owner._live();
      final rejected = await owner.apply(
        RuntimeObjectTransaction._(
          tx.id,
          changes,
          removed,
          descriptors,
          Map.unmodifiable(expected),
        ),
      );
      if (rejected.isNotEmpty) return _finish(rejected);
      if (!await owner.wasApplied(tx.id))
        throw StateError('No durable application receipt');
    }
    owner._commit(pending: null, received: tx.id, agreed: tx);
    return _finish({});
  }

  Uint8List _finish(Set<String> conflicts) {
    final tx = _incoming!;
    final keys = conflicts.intersection(tx.index.keys.toSet());
    if (conflicts.isNotEmpty && keys.isEmpty) keys.addAll(tx.index.keys);
    owner._conflicts.addAll(keys);
    _bodies.clear();
    _local = null;
    _incoming = null;
    _next = _accept;
    return _control({
      'id': tx.id,
      if (keys.isEmpty) 'applied': true else 'conflict': keys.toList(),
    });
  }
}

final _emptyVersion = sha256.convert(const <int>[]).toString();

// Preserve the host's atomic groups. Resolve changed dependencies lazily so
// unrelated groups can still publish after a conflict in another document.
Iterable<_Proposal> _planChanges(
  RuntimeObjectSession owner,
  RuntimeObjectInventory snapshot,
) sync* {
  final groups = <String, Set<String>>{};
  String group(String key) => snapshot.groups[key] ?? '';
  bool changed(String key) => snapshot.versions[key] != owner._base[key];
  for (final key in snapshot.versions.keys.followedBy(snapshot.removed)) {
    if (changed(key)) (groups[group(key)] ??= {}).add(key);
  }
  for (final entry in groups.entries) {
    final selected = <String>{};
    final visited = <String>{};
    final work = [entry.key];
    while (work.isNotEmpty) {
      final next = work.removeLast();
      if (!visited.add(next)) continue;
      for (final key in groups[next]!) {
        if (!changed(key)) continue;
        selected.add(key);
        for (final d in snapshot.dependencies[key] ?? const <String>{}) {
          if (changed(d)) work.add(group(d));
        }
      }
    }
    if (selected.isEmpty || selected.any(owner._conflicts.contains)) continue;
    final specs = [
      for (final key in selected.toList()..sort())
        _Spec(key, owner._base[key], snapshot.versions[key], {
          for (final d
              in (snapshot.dependencies[key] ?? const <String>{}).toList()
                ..sort())
            d: snapshot.versions[d]!,
        }, snapshot.descriptors[key]),
    ];
    yield _Proposal(owner._sending, _nonce(), specs);
  }
}
