import 'dart:async';

import 'library_repository.dart';

enum NoteProviderStorageState {
  dormant,
  opening,
  ready,
  stopping,
  closed,
  failed,
}

/// App-local storage lifecycle for the independently running sync SDK.
/// Opening this host never constructs an editor or runs UI maintenance.
/// Optional cross-process bridges authenticate callers separately; background
/// engines must coordinate exclusive repository ownership before using a host.
class NoteProviderStorageHost {
  NoteProviderStorageHost({
    Future<LibraryRepository> Function()? openRepository,
  }) : _openRepository = openRepository ?? LibraryRepository.openCatalog,
       _ownsRepository = true;

  /// A foreground executor can lend its existing repository. Stopping this
  /// host drains provider operations but leaves the foreground owner intact.
  NoteProviderStorageHost.borrowed(LibraryRepository repository)
    : _openRepository = (() async => repository),
      _ownsRepository = false,
      _repository = repository,
      _state = NoteProviderStorageState.ready;

  final Future<LibraryRepository> Function() _openRepository;
  final bool _ownsRepository;
  LibraryRepository? _repository;
  Future<LibraryRepository>? _opening;
  Completer<void>? _drained;
  Future<void>? _closing;
  int _activeOperations = 0;
  NoteProviderStorageState _state = NoteProviderStorageState.dormant;

  NoteProviderStorageState get state => _state;
  int get activeOperations => _activeOperations;

  Future<LibraryRepository> _getRepository() async {
    if (_repository case final repository?) return repository;
    final opening = _opening ??= () async {
      if (_state != NoteProviderStorageState.stopping) {
        _state = NoteProviderStorageState.opening;
      }
      try {
        final repository = await _openRepository();
        _repository = repository;
        if (_state != NoteProviderStorageState.stopping) {
          _state = NoteProviderStorageState.ready;
        }
        return repository;
      } catch (_) {
        if (_state != NoteProviderStorageState.stopping) {
          _state = NoteProviderStorageState.dormant;
        }
        rethrow;
      }
    }();
    try {
      return await opening;
    } finally {
      if (identical(_opening, opening)) _opening = null;
    }
  }

  /// Admits a local app/SDK operation, not an untrusted RPC callback.
  /// Await all repository work inside [operation] so shutdown can drain it.
  Future<T> withRepository<T>(
    Future<T> Function(LibraryRepository repository) operation,
  ) async {
    if (_state == NoteProviderStorageState.stopping ||
        _state == NoteProviderStorageState.closed ||
        _state == NoteProviderStorageState.failed) {
      throw StateError('提供者存储正在结束、已关闭或释放失败');
    }
    _activeOperations++;
    try {
      return await operation(await _getRepository());
    } finally {
      _activeOperations--;
      if (_activeOperations == 0) {
        _drained?.complete();
        _drained = null;
      }
    }
  }

  /// Stops admission before draining. A failed save keeps the owned repository
  /// available for recovery; it must not be discarded or release a native lease.
  Future<void> close() {
    if (_state == NoteProviderStorageState.closed) return Future.value();
    if (_closing case final closing?) return closing;
    _state = NoteProviderStorageState.stopping;
    final completion = Completer<void>();
    _closing = completion.future;
    unawaited(() async {
      var releasing = false;
      try {
        if (_activeOperations != 0) {
          _drained ??= Completer<void>();
          await _drained!.future;
        }
        final repository = _repository;
        if (repository != null && _ownsRepository) {
          await repository.flushOrThrow();
          releasing = true;
          await repository.close();
        }
        _repository = null;
        _state = NoteProviderStorageState.closed;
        completion.complete();
      } catch (error, stack) {
        if (releasing) {
          _state = NoteProviderStorageState.failed;
        } else if (_repository == null) {
          _state = NoteProviderStorageState.dormant;
        } else {
          _state = NoteProviderStorageState.ready;
        }
        completion.completeError(error, stack);
      } finally {
        // Disposal may have partially closed the repository. Reusing it or
        // reporting a subsequent close as successful would hide a lost lease.
        if (_state != NoteProviderStorageState.failed) _closing = null;
      }
    }());
    return completion.future;
  }
}
