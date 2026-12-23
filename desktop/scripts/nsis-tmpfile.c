/* Build-host compatibility adapter for environments with no /tmp directory.
 * Loaded ONLY into makensis, never into Electron or the produced application.
 * It creates an anonymous temporary file under the explicitly supplied,
 * already-writable build directory. It changes no permission or network API.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static FILE *build_tmpfile(void) {
  const char *directory = getenv("QINGJIAN_BUILD_TMPDIR");
  if (!directory || directory[0] != '/') { errno = EINVAL; return NULL; }
  const size_t length = strlen(directory) + sizeof("/nsis-XXXXXX");
  char *name = malloc(length);
  if (!name) return NULL;
  snprintf(name, length, "%s/nsis-XXXXXX", directory);
  int descriptor = mkstemp(name);
  int saved_errno = errno;
  if (descriptor >= 0 && unlink(name) != 0) {
    saved_errno = errno; close(descriptor); descriptor = -1;
  }
  free(name);
  if (descriptor < 0) { errno = saved_errno; return NULL; }
  FILE *file = fdopen(descriptor, "w+b");
  if (!file) { saved_errno = errno; close(descriptor); errno = saved_errno; }
  return file;
}

FILE *tmpfile(void) { return build_tmpfile(); }
FILE *tmpfile64(void) { return build_tmpfile(); }
