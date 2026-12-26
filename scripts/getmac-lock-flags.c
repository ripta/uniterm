// Clears the Darwin notification states named on the command line. Fails when one stays set.
#include <notify.h>
#include <stdint.h>
#include <stdio.h>

int main(int argc, char **argv) {
  int failed = 0;

  for (int i = 1; i < argc; i++) {
    int token = 0;
    uint64_t before = 0, after = 0;

    if (notify_register_check(argv[i], &token) != NOTIFY_STATUS_OK) {
      fprintf(stderr, "%s could not be read\n", argv[i]);
      failed = 1;
      continue;
    }

    notify_get_state(token, &before);
    if (before != 0) {
      notify_set_state(token, 0);
      notify_post(argv[i]);
    }
    notify_get_state(token, &after);

    printf("%s was %llu, now %llu\n", argv[i], before, after);
    if (after != 0) failed = 1;
  }

  return failed;
}
