const sha256HexWidth = 64;

// These fields are checked for every index entry on cold open. Walk the
// fixed-width ASCII directly, without allocating regex matches or substrings.
bool hasSha256HexAt(String value, int start) {
  if (start < 0 || value.length - start < sha256HexWidth) return false;
  for (var i = start; i < start + sha256HexWidth; i++) {
    final c = value.codeUnitAt(i);
    if ((c < 48 || c > 57) && (c < 97 || c > 102)) return false;
  }
  return true;
}
