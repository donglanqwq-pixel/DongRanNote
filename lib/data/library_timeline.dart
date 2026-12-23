import 'dart:developer' as developer;

import 'package:flutter/foundation.dart';

final _clock = Stopwatch()..start();

/// Diagnostic builds emit fixed stage names and monotonic times, never note
/// contents, paths, identifiers or exception text. Normal builds emit nothing.
void markLibraryPhase(String phase) {
  if (!const bool.fromEnvironment('NOTE_TRACE_LIBRARY')) return;
  final event = 'note.library.$phase';
  developer.Timeline.instantSync(event);
  if (!kIsWeb) {
    debugPrintSynchronously(
      '[note-library] +${_clock.elapsedMicroseconds}us $event',
    );
  }
}
