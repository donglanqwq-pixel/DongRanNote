#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static int verify(FILE *file) {
  struct stat status;
  char buffer[16] = {0};
  if (!file) return 1;
  if (fstat(fileno(file), &status) != 0 || status.st_nlink != 0 || (status.st_mode & 0777) != 0600) return 2;
  if (fwrite("local-only", 1, 10, file) != 10 || fseek(file, 0, SEEK_SET) != 0) return 3;
  if (fread(buffer, 1, 10, file) != 10 || strcmp(buffer, "local-only") != 0) return 4;
  return fclose(file) != 0;
}

int main(void) {
  int result = verify(tmpfile());
  if (result) return result;
  result = verify(tmpfile64());
  if (result) return result;
  puts("tmpfile and tmpfile64: anonymous mode-0600 files, read/write/seek passed");
  return 0;
}
