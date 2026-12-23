/// Isolated protocol model. No application storage adapter imports this file.
/// Ownership/reservation here coordinate ONE in-memory store instance, not OS
/// processes. Production requires a real cross-process/window ownership fence.
library;

class PrototypeConflict implements Exception {}
class PrototypeBusy implements Exception {}
class PrototypeUnsupportedVersion implements Exception {}
class PrototypeAcknowledgementLost implements Exception {}

class PrototypeHead {
  PrototypeHead(this.revision, Iterable<String> base, Iterable<String> log,
      {this.commitId = 'initial'})
    : base = List.unmodifiable(base), log = List.unmodifiable(log);
  final int revision;
  final String commitId;
  final List<String> base;
  final List<String> log;
  List<String> get ordered => [...base, ...log];
}

class PrototypeBatch {
  PrototypeBatch(this.expectedRevision, Map<String, String> blocks, this.head,
      {this.compaction = false}) : blocks = Map.unmodifiable(blocks);
  final int expectedRevision;
  final Map<String, String> blocks;
  final PrototypeHead head;
  final bool compaction;
}

bool _same(List<String> a, List<String> b) =>
    a.length == b.length && List.generate(a.length, (i) => a[i] == b[i]).every((v) => v);

/// Atomic/CAS oracle only. This does not claim fsync or IndexedDB guarantees.
class PrototypeAtomicStore {
  Map<String, String> _blocks = {};
  PrototypeHead _head = PrototypeHead(0, [], []);
  final Set<String> _slots = {};
  String? _owner;
  int _sequence = 0;
  bool failNext = false;
  bool loseNextAcknowledgement = false;
  PrototypeHead get head => _head;
  Map<String, String> get blocks => Map.unmodifiable(_blocks);
  int get unacknowledgedStrokes => _slots.length;

  String _id(String kind) => '$kind/${++_sequence}';
  String acquireWriter(String label, {int supportedVersion = 2}) {
    if (supportedVersion < 2) throw PrototypeUnsupportedVersion();
    if (_owner != null) throw PrototypeBusy();
    return _owner = _id('session/$label');
  }
  void requireOwner(String owner) {
    if (_owner != owner) throw PrototypeBusy();
  }
  void releaseWriter(String owner) {
    requireOwner(owner);
    if (_slots.isNotEmpty) throw StateError('Unacknowledged strokes remain');
    _owner = null;
  }
  String? reserve(String owner) {
    requireOwner(owner);
    if (_slots.length >= 20) return null;
    final id = _id('stroke');
    _slots.add(id);
    return id;
  }
  void releaseSlots(String owner, Iterable<String> ids) {
    requireOwner(owner);
    for (final id in ids) {
      if (!_slots.remove(id)) throw StateError('Unknown reservation');
    }
  }

  void _commit(String owner, PrototypeBatch batch) {
    requireOwner(owner);
    if (_head.revision != batch.expectedRevision) throw PrototypeConflict();
    if (batch.head.revision != _head.revision + 1 ||
        batch.head.commitId == _head.commitId || batch.head.commitId.isEmpty) {
      throw StateError('Invalid revision or commit identifier');
    }
    final previous = _head.ordered;
    final next = batch.head.ordered;
    if (next.toSet().length != next.length) throw StateError('Duplicate operation');
    if (batch.compaction) {
      if (!_same(previous, next) || batch.blocks.isNotEmpty) {
        throw StateError('Compaction changed ordered logical content');
      }
    } else if (next.length < previous.length ||
        !_same(previous, next.take(previous.length).toList())) {
      throw StateError('Append transaction changed committed history');
    }
    final staged = {..._blocks};
    for (final entry in batch.blocks.entries) {
      if (staged.containsKey(entry.key) && staged[entry.key] != entry.value) {
        throw StateError('Immutable block overwritten');
      }
      staged[entry.key] = entry.value;
    }
    if (next.any((key) => !staged.containsKey(key))) {
      throw StateError('Head references missing block');
    }
    if (failNext) {
      failNext = false;
      throw StateError('Injected failure before publication');
    }
    _blocks = staged;
    _head = batch.head;
    if (loseNextAcknowledgement) {
      loseNextAcknowledgement = false;
      throw PrototypeAcknowledgementLost();
    }
  }

  List<String> read() => [for (final key in _head.ordered) _blocks[key]!];
}

class PrototypeWriter {
  PrototypeWriter(this.store, {required String writerId, int supportedVersion = 2})
    : _owner = store.acquireWriter(writerId, supportedVersion: supportedVersion),
      _observed = store.head;
  final PrototypeAtomicStore store;
  final String _owner;
  PrototypeHead _observed;
  final Map<String, String> _pending = {};
  final Set<String> _active = {};
  PrototypeBatch? _inFlight;
  int get unsavedOperations => _pending.length + _active.length;
  bool get flushRequired => store.unacknowledgedStrokes >= 20;
  bool get flushRecommended => _pending.length >= 10;

  /// Reserve BEFORE displaying a new stroke. Null means explicit backpressure;
  /// the caller must not silently drop input or claim this stroke was accepted.
  String? beginStroke() {
    final id = store.reserve(_owner);
    if (id != null) _active.add(id);
    return id;
  }
  void finishStroke(String id, String operation) {
    store.requireOwner(_owner);
    if (!_active.remove(id)) throw StateError('No active stroke reservation');
    _pending[id] = operation;
  }
  void cancelStroke(String id) {
    store.requireOwner(_owner);
    if (!_active.remove(id)) throw StateError('No active stroke reservation');
    store.releaseSlots(_owner, [id]);
  }
  bool tryRecord(String operation) {
    final id = beginStroke();
    if (id == null) return false;
    finishStroke(id, operation);
    return true;
  }

  /// Split prepare/publish allows tests to model input during asynchronous work.
  /// Pending entries remain reserved until durable acknowledgement/reconciliation.
  PrototypeBatch? prepareFlush() {
    store.requireOwner(_owner);
    if (_inFlight != null) return _inFlight;
    if (_pending.isEmpty) return null;
    return _inFlight = PrototypeBatch(_observed.revision, _pending,
      PrototypeHead(_observed.revision + 1, _observed.base,
        [..._observed.log, ..._pending.keys], commitId: store._id('commit')));
  }
  void publishFlush(PrototypeBatch batch) {
    store.requireOwner(_owner);
    if (!identical(batch, _inFlight)) throw StateError('Unknown flush');
    try {
      store._commit(_owner, batch);
    } on PrototypeAcknowledgementLost {
      // Real adapters must explicitly query durable state after uncertain results.
      if (store.head.commitId != batch.head.commitId) rethrow;
    }
    _observed = batch.head;
    for (final id in batch.blocks.keys) { _pending.remove(id); }
    store.releaseSlots(_owner, batch.blocks.keys);
    _inFlight = null;
  }
  void flush() {
    final batch = prepareFlush();
    if (batch != null) publishFlush(batch);
  }

  PrototypeBatch prepareCompaction() {
    store.requireOwner(_owner);
    if (_inFlight != null) throw StateError('Flush is in flight');
    return PrototypeBatch(_observed.revision, {}, PrototypeHead(
      _observed.revision + 1, _observed.ordered, [],
      commitId: store._id('compact')), compaction: true);
  }
  void publishCompaction(PrototypeBatch prepared) {
    store.requireOwner(_owner);
    if (!prepared.compaction || _inFlight != null) {
      throw StateError('Invalid compaction publication');
    }
    try {
      store._commit(_owner, prepared);
    } on PrototypeAcknowledgementLost {
      if (store.head.commitId != prepared.head.commitId) rethrow;
    }
    _observed = prepared.head;
  }
  void close() {
    store.requireOwner(_owner);
    if (_active.isNotEmpty) throw StateError('Stroke still active');
    while (_pending.isNotEmpty || _inFlight != null) {
      flush();
    }
    store.releaseWriter(_owner);
  }
}
