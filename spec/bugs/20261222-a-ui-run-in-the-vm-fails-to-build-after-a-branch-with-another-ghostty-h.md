# A UI run in the VM fails to build after a run of a branch with another `ghostty.h`

**Status:** open
**Observed:** 2026-12-22, and again on 2026-12-25, each time while two sessions shared the `uniterm-ui` VM

## Observed

`make test-app-select` in the VM stopped with "Testing cancelled because the build failed", and no test ran. The error
was that `ghostty.h` "has been modified since the module file" `GhosttyKit-<hash>.pcm` was built, with "size changed
from expected 47473 to 43252". The branch under test was fine. The last UI run in the VM had been for a branch whose
Ghostty patches add to `ghostty.h`.

## Cause

`scripts/ui-test-vm-guest.sh` keeps one checkout and one `.build/DerivedData-test` for every branch, so the build stays
warm. Xcode's explicit module build kept the compiled GhosttyKit module from the other branch, in
`Build/Intermediates.noindex/SwiftExplicitPrecompiledModules`, and did not rebuild it for the changed header. Why Xcode
missed the change is not known.

## Repro

1. Run `make test-app-select` in the VM from a branch whose Ghostty patches change `ghostty.h`.
2. Run it again from a branch without those patches.

Expected: the second run builds and tests. Actual: it fails to build `TerminalSurface` with the error above. The failure
was seen twice, the second time after three runs of a branch with other Ghostty patches. Both times, deleting the
`GhosttyKit-*.pcm` files just before the run, with the VM lock held, let the same tree build and pass its tests.

## Fix

The guest script should drop the compiled GhosttyKit modules when the Ghostty artifact differs from the last run's. One
design call: how it tells.

- Record the Ghostty artifact key beside the build, and delete `GhosttyKit-*.pcm` when the key changes. The build stays
  warm for runs of one branch.
- Delete the files before every UI run. It is simpler, and it rebuilds that module each time.

## Workarounds

Delete `GhosttyKit-*.pcm` from that folder in the VM, then run again. Hold `/tmp/uniterm-ui-vm-<uid>.lock` across both
steps, or another session's run can put its own module back in between.

## Seen again

On 2026-12-25 two UI runs in a row failed to build this way, and no test ran. Another session had just run UI tests
for a worktree branch in the VM. Deleting the three `GhosttyKit-*.pcm` cache files in the VM, with the VM lock held,
let the third run build and pass.
