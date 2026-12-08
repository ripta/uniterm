#ifndef FILE_CALL_PROBE_H
#define FILE_CALL_PROBE_H

#include <stdbool.h>
#include <stddef.h>

/// One file-system call that named a watched path.
typedef struct {
  char call[32];
  char path[512];
  bool on_main_thread;
} fcp_event;

/// Rebinds the file-system calls of the image that holds this probe, so each call on a path that
/// contains `marker` is recorded with its thread. The marker is a unique name, so the path is seen
/// whether it is spelled with a symlink or resolved. libghostty is linked into the same image.
/// Returns false when no stub could be rebound. Rebinding works on the image's own stubs, so a
/// call made from another image, such as Foundation, is not seen.
bool fcp_install(const char* marker);

/// Restores every stub and stops recording. The recorded events stay readable.
void fcp_uninstall(void);

/// Forgets the recorded events.
void fcp_reset(void);

/// How many slots are claimed. A slot a hook is still filling reads as absent from `fcp_event_at`.
size_t fcp_event_count(void);
bool fcp_event_at(size_t index, fcp_event* out);

/// How many stubs the install rebound. A probe that rebinds none sees nothing.
size_t fcp_rebound_count(void);

/// A `chdir` into `path` and back, and a `readlink` of it, made from this image.
int fcp_selftest_chdir_readlink(const char* path);

/// An `openat` made from this image, for a test to show the probe records a main-thread call.
int fcp_selftest_openat(const char* path);

#endif
