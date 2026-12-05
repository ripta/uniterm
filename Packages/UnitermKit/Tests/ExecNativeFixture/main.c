#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

// A native entry for the exec driver tests. It runs the program its first argument names, with the
// remaining arguments, in place of itself. Its own process becomes the driver, so a test sees the
// process that uniterm spawned from the verified copy. The entry's own path is passed on in
// UNITERM_TEST_ENTRY, since that path is what a test needs to tell the copy from the package.
int main(int argc, char **argv) {
  if (argc < 2) {
    fprintf(stderr, "usage: entry PROGRAM [ARGUMENT...]\n");
    return 64;
  }

  setenv("UNITERM_TEST_ENTRY", argv[0], 1);
  execv(argv[1], argv + 1);
  perror("execv");

  return 71;
}
