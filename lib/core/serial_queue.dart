import 'dart:async';

/// Each owner chooses its own queue. Waiting for settlement orders work;
/// only the caller of run receives the result (including failure) of a job.
class SerialQueue {
  Future<void>? _tail;
  bool get busy => _tail != null;
  Future<void> get settled => _tail ?? Future<void>.value();

  Future<T> run<T>(Future<T> Function() action) {
    final result = settled.then((_) => action());
    late final Future<void> next;
    void release() {
      if (identical(_tail, next)) _tail = null;
    }

    next = result.then<void>(
      (_) => release(),
      onError: (Object _, StackTrace _) => release(),
    );
    _tail = next;
    return result;
  }
}

/// Serialize handles to the same directory without holding up unrelated
/// directories. Cross-process locking is still the responsibility of the store.
class DirectoryQueue {
  final _active = <String, SerialQueue>{};

  Future<void>? pending(String path) => _active[path]?._tail;

  Future<T> run<T>(String path, Future<T> Function() action) {
    final queue = _active.putIfAbsent(path, SerialQueue.new);
    return queue.run(action).whenComplete(() {
      if (!queue.busy) _active.remove(path);
    });
  }
}
