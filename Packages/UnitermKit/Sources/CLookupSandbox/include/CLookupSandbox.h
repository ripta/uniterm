#ifndef CLOOKUPSANDBOX_H
#define CLOOKUPSANDBOX_H

// Puts this process under the sandbox profile, for good. Returns 0 once it holds.
int uniterm_sandbox_apply(const char *profile);

#endif
