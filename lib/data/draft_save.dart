import 'dart:async';

/// One writer per draft. A close and a debounce that overlap await the same
/// drain. Edits made during a write need another snapshot, not another writer.
abstract class DraftSave {
  DraftSave(this._delay, {this.onSettled});
  final Duration _delay;
  final void Function()? onSettled;
  Timer? _timer;
  Completer<bool>? _writing;
  bool _dirty = false;
  bool _failed = false;
  bool get failed => _failed;
  bool get hasPending => _dirty || _writing != null;

  Future<void> saveSnapshot();

  void changed() {
    _dirty = true;
    _failed = false;
    if (_writing != null) return;
    _timer?.cancel();
    _timer = Timer(_delay, flush);
  }

  Future<bool> flush() {
    _timer?.cancel();
    _timer = null;
    final writing = _writing;
    if (writing != null) return writing.future;
    if (!_dirty) return Future.value(true);
    final completion = _writing = Completer<bool>();
    unawaited(_drain(completion));
    return completion.future;
  }

  Future<void> _drain(Completer<bool> completion) async {
    while (_dirty) {
      _dirty = false;
      try {
        await saveSnapshot();
        _failed = false;
      } catch (_) {
        _dirty = true;
        _failed = true;
        break;
      }
    }
    _writing = null;
    completion.complete(!_failed);
    onSettled?.call();
  }
}

/// The visible edits are also the retry buffer. Retire only fields that
/// still match the saved values, not subsequent edits to the same setting.
class PreferenceDraft extends DraftSave {
  PreferenceDraft(this._save, {super.onSettled})
    : super(const Duration(milliseconds: 180));

  final Future<void> Function(Map<String, dynamic>) _save;
  final _pending = <String, dynamic>{};

  Map<String, dynamic> overlay(Map<String, dynamic> saved) =>
      _pending.isEmpty ? saved : {...saved, ..._pending};

  void edit(Map<String, dynamic> patch) {
    _pending.addAll(patch);
    changed();
  }

  @override
  Future<void> saveSnapshot() async {
    if (_pending.isEmpty) return;
    final batch = Map.of(_pending);
    await _save(batch);
    _pending.removeWhere(
      (key, value) => batch.containsKey(key) && batch[key] == value,
    );
  }
}
