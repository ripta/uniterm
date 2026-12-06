#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

// An interpreter for the exec driver tests that re-launches itself, as a Homebrew framework Python
// does. It runs perl with its own arguments in place of itself, so the process that reads the
// script is not the one uniterm spawned. Its own path is passed on in UNITERM_TEST_INTERPRETER,
// which tells a test the launcher ran. Copying it elsewhere makes a locally built interpreter.
int main(int argc, char **argv) {
  if (argc < 2) {
    fprintf(stderr, "usage: interpreter SCRIPT [ARGUMENT...]\n");
    return 64;
  }

  setenv("UNITERM_TEST_INTERPRETER", argv[0], 1);
  argv[0] = "perl";
  execv("/usr/bin/perl", argv);
  perror("execv");

  return 71;
}
