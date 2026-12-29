# A UI run in the VM fails to build after a run of a branch with another `ghostty.h`

**Status:** fixed 2026-12-28
**Fixed:** 2026-12-28
**Observed:** 2026-12-22, and again on 2026-12-25, each time while two sessions shared the `uniterm-ui` VM
**Estimate:** small; no open design decisions. Delete `GhosttyKit-*.pcm` before every Xcode build in the Makefile.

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

## Triage, 2026-12-28

Reproduced in `uniterm-ui` with a throwaway checkout in the VM's temp folder. The VM's own checkout was not changed.

- The second Ghostty artifact was a copy of the current one with one more declaration in `ghostty.h`, linked through
  `GHOSTTY_CACHE_DIR`. Its header was newer than the compiled modules, as a later artifact's is.
- `make build` on the first artifact passed. `make build` on the second, with a changed `TerminalSurface` source,
  passed. `make build` back on the first, with that source changed again, failed with "has been modified since the
  module file" and "size changed from expected 51490 to 51413".
- Deleting every `GhosttyKit-*.pcm` under `.build/DerivedData` made the same tree build.
- So `make build` and `.build/DerivedData` are affected too, not only the UI test folder. A run directly on a Mac keeps
  both folders across branches in the same way.
- `swift build --target TerminalSurface` passed through the same switches. The package tests are not affected.

Deleting the files before an unchanged `make build` cost nothing measurable: 14 and 16 seconds, against 15 and 17
without, and no Swift file recompiled.

So delete them before every Xcode build rather than record the artifact key. A branch without the fix can share the VM's
checkout. It builds its own modules and leaves the recorded key alone, so the next fixed run would keep stale ones.

## Fixed, 2026-12-28

Every recipe that builds with Xcode now runs `scripts/drop-ghosttykit-modules.sh` on its DerivedData folder first, which
deletes the compiled `GhosttyKit-*.pcm` modules: `build`, `test-app-here`, `test-app-select-here`, and
`test-app-shard-here` in the `Makefile`. The UI recipes run it under the screen lock, and the shard recipe also before
its `build-for-testing`. The guest script is unchanged. A switch between branches with different `ghostty.h` files no
longer leaves a module from the other header for the next build.

`make test-ci` checks that the modules are gone when each build starts. It does not reproduce Xcode's failure.
