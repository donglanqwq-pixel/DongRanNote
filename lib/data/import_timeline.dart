import 'dart:developer' as developer;

/// Diagnostic builds mark phase boundaries without recording note content.
void markImportPhase(String phase) {
  if (const bool.fromEnvironment('NOTE_TRACE_IMPORT')) {
    developer.Timeline.instantSync('note.import.$phase');
  }
}
