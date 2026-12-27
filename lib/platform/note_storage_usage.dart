class NoteStorageUsage {
  const NoteStorageUsage({
    this.libraryBytes = 0,
    this.journalBytes = 0,
    this.attachmentBytes = 0,
    this.syncOtherBytes = 0,
    this.cacheBytes = 0,
    this.otherBytes = 0,
    this.incomplete = false,
  });

  final int libraryBytes;
  final int journalBytes;
  final int attachmentBytes;
  final int syncOtherBytes;
  final int cacheBytes;
  final int otherBytes;
  final bool incomplete;

  int get totalBytes =>
      libraryBytes +
      journalBytes +
      attachmentBytes +
      syncOtherBytes +
      cacheBytes +
      otherBytes;
}
