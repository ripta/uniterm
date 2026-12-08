// Ends a test process whose runner is gone.
//
// SwiftPM starts xctest in a process group of its own, so cancelling a `swift test` never signals
// it. A hung test then outlives the run with its windows on screen, and nothing ever ends it. This
// constructor watches the process that started the test bundle and exits as soon as it exits.
//
// The process that starts the bundle must outlive the tests. `swift test` and xcodebuild both
// do. When it exits first, the tests stop at once: the guard writes one line to stderr and ends
// the process with `_exit(1)`, so no later test runs and no test teardown runs.
//
// A test's children would outlive it. An exec driver runs in a process group of its own, and only
// a live host ends that group. So the guard ends every descendant of this process with SIGKILL
// before it exits.
//
// It cannot reach a process whose parent already exited, since launchd adopted it and nothing
// links it to this process. It cannot reach a child that holds another user's identity, such as the
// root-owned `login` of a terminal session, which refuses the signal. It never runs when this
// process is itself killed or crashes.
//
// It is linked into the package's one test bundle, so it guards every test target.

#include <errno.h>
#include <libproc.h>
#include <pthread.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <sys/event.h>
#include <unistd.h>

static void end_descendants(void) {
  int reported = proc_listallpids(NULL, 0);

  if (reported <= 0) return;

  // The return value of the sizing call counts pids on some releases and bytes on others, so the
  // buffer is generous, and empty slots are skipped.
  int capacity = reported + 256;
  pid_t *pids = calloc((size_t)capacity, sizeof(pid_t));
  pid_t *parents = calloc((size_t)capacity, sizeof(pid_t));
  pid_t *groups = calloc((size_t)capacity, sizeof(pid_t));
  bool *marked = calloc((size_t)capacity, sizeof(bool));

  if (pids == NULL || parents == NULL || groups == NULL || marked == NULL) goto done;

  int filled = proc_listallpids(pids, capacity * (int)sizeof(pid_t));

  if (filled <= 0) goto done;
  if (filled > capacity) filled = capacity;

  pid_t self = getpid();
  pid_t own_group = getpgrp();

  for (int index = 0; index < filled; index++) {
    struct proc_bsdinfo info;

    if (pids[index] <= 0) continue;

    if (proc_pidinfo(pids[index], PROC_PIDTBSDINFO, 0, &info, sizeof info) != (int)sizeof info) {
      pids[index] = 0;
      continue;
    }

    parents[index] = (pid_t)info.pbi_ppid;
    groups[index] = (pid_t)info.pbi_pgid;
  }

  bool changed = true;

  while (changed) {
    changed = false;

    for (int index = 0; index < filled; index++) {
      if (pids[index] <= 1 || marked[index] || pids[index] == self) continue;

      bool parent_is_self = parents[index] == self;
      bool parent_is_marked = false;

      for (int other = 0; other < filled && !parent_is_marked && !parent_is_self; other++) {
        parent_is_marked = marked[other] && pids[other] == parents[index];
      }

      if (parent_is_self || parent_is_marked) {
        marked[index] = true;
        changed = true;
      }
    }
  }

  for (int index = 0; index < filled; index++) {
    if (!marked[index]) continue;

    kill(pids[index], SIGKILL);

    // A driver leads its own group, and its group may hold processes launchd adopted already.
    if (groups[index] == pids[index] && groups[index] != own_group) killpg(groups[index], SIGKILL);
  }

done:
  free(pids);
  free(parents);
  free(groups);
  free(marked);
}

static void end_test_process(void) {
  static const char message[] =
      "the test runner that started this process is gone, so the tests stop here\n";

  write(STDERR_FILENO, message, sizeof message - 1);
  end_descendants();
  _exit(1);
}

static void *watch_runner(void *argument) {
  pid_t runner = (pid_t)(intptr_t)argument;
  int queue = kqueue();

  if (queue < 0) return NULL;

  struct kevent change;
  struct kevent event;

  EV_SET(&change, runner, EVFILT_PROC, EV_ADD | EV_ONESHOT, NOTE_EXIT, 0, NULL);

  for (;;) {
    int count = kevent(queue, &change, 1, &event, 1, NULL);

    if (count < 0 && errno == EINTR) continue;

    // A runner that exited before the watch began is reported as an error on the event.
    if (count < 0) {
      if (errno == ESRCH) end_test_process();

      return NULL;
    }

    if (count == 1 && (event.flags & EV_ERROR) != 0 && event.data != ESRCH) return NULL;

    end_test_process();
  }
}

__attribute__((constructor)) static void start_test_process_guard(void) {
  pid_t runner = getppid();

  // A process launchd started directly has no runner to outlive.
  if (runner <= 1) return;

  pthread_t thread;

  if (pthread_create(&thread, NULL, watch_runner, (void *)(intptr_t)runner) == 0) {
    pthread_detach(thread);
  }
}
