#include "CLookupSandbox.h"

#include <sandbox.h>

// sandbox_init is deprecated, and macOS has no replacement that takes a profile of the caller's own.
// Swift's Darwin module leaves sandbox.h out, so the call is made here.
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

int uniterm_sandbox_apply(const char *profile) {
  char *message = NULL;
  int status = sandbox_init(profile, 0, &message);

  if (message != NULL) {
    sandbox_free_error(message);
  }

  return status;
}
