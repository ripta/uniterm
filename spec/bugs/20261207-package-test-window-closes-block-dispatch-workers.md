# Window closes leave dispatch workers blocked in AppKit's animation loop

**Status:** open. Fixed in the package tests. The app still leaves a few threads behind when windows close at once.
**Estimate:** not sized for the app. Why the animations never end is unknown.
**Triaged:** 2026-12-07 (not reproduced; see investigation notes)
**Observed:** 2026-11-06, during the UTERM-017 M1-M3 work, when a full `make test-package` hung
**Validation:** confirmed on 2026-11-06 by an in-process thread walk. On 2026-12-07 the code was read again and holds
no fix. The thread count was not measured again.

## Observed

A full `make test-package` hung on 2026-11-06. 70 of 76 threads were blocked in `-[NSAnimation _runBlocking]`. The
report `spec/reports/20261106-uterm-017-m1-m3-status-bar-placement.md` near line 170 records the walk. The blocked
threads were GCD workers. Window closes in earlier package tests left them there, so the global pool had almost none
left. A later test that queued its work on that pool never ran it.

Setting `animationBehavior = .none` made the failing test pass. That change did not land. The one fix that landed
moved the status flood test onto its own threads, in `Packages/UnitermKit/Tests/StatusKitTests/StderrIngressTests.swift`
near line 21. The leak itself stayed. UTERM-017's As built block near line 432 says so.

No source or test file sets `animationBehavior` or names `NSAnimation` today. `WindowFixture.cleanUp()` in
`Packages/UnitermKit/Tests/WindowKitTests/WindowFixture.swift` near line 135 discards defaults and closes nothing. 45
package test files call `window?.close()` or `window.close()`. The report counted 5 such calls at the time. Any
package test that queues work on the global pool after those closes can stall the same way. `spec/flaky-tests.md` and
UTERM-046 do not cover it.

## Fixed in the package tests

The test process turns window animations off for itself, in "Turn window animations off in the package tests". The
`TestWindowAnimations` target sets `NSAutomaticWindowAnimationsEnabled` to `NO` in the process's argument domain when the
test bundle loads. That covers every package test, and it changes nothing outside the process. The user chose this over
the options under "Options considered".

Measured on 2026-12-26 in the UI test VM, on macOS 26.6.2, over package half 1 with threads counted about once a second:

- Before: threads piled up, and 13 or more were still blocked near the end. The heap held `_NSWindowTransformAnimation`
  objects, AppKit's window open and close animation.
- After: at most 2 were blocked at once, and none stayed. The VM's own setting still had animations on.

The likely cost of the pile-up was CI run 51924086909, where 11 tests of half 1 failed waiting for a directory check.
Holding all but one of the VM's dispatch threads made the same 11 tests fail with the same assertions. That run logged no
thread counts, so the cause there is inferred.

## Still open: the app

A throwaway UI test opened windows with Cmd-N and closed them with Cmd-W in the app, with animations on, in the same VM:

| Time each window stayed open | Windows | Threads still blocked |
| --- | --- | --- |
| No added wait, about 0.7 s per open and close | 70, then Settings 15 times | 4, unchanged after 30 s idle |
| 1 s added | 32 in each of 4 launches | 0 |

So a window that closes right after it opens can leave a thread behind, and one that stays open for a second or two did
not. At 4 threads in 85 quick closes, it would take more than 1,000 in one launch to use up the 64 threads. A user's
animations cannot be turned off for this, so a fix has to find why the animation never ends. macOS 27, a locked screen, a
sleeping display, sheets, and panels were not tried in the app.

## Options considered

The package tests' fix had this design call:

- In the shared fixtures, such as `WindowFixture`, plus each test file that builds its own window. This keeps product
  code unchanged, but a new test that builds a window by hand can leak again.
- In the product, behind an injected setting that the test host sets. One place covers every window, at the cost of a
  test-only switch in product code.
- Find out first why a close runs a blocking animation on a worker thread at all. A close off the main thread would be
  a bug of its own.

## Repro

In the package tests, before the fix: run the full `make test-package`. A hang shows as a run that stops making
progress. Sample the test process with `sample` or walk its threads. Most threads sit in `-[NSAnimation _runBlocking]`.

## Investigation notes

Triage run, 2026-12-07.

- The code holds no fix. A search of the sources and packages finds no `animationBehavior` and no `NSAnimation`.
- A throwaway probe (outside the repo) made 200 unshown windows and 50 ordered-front windows. It closed each on the main
  thread with `isReleasedWhenClosed = false`. The process went from 4 threads to 5. A plain main-thread close does not
  leave workers blocked.
- The report's walk shows the blocked threads were GCD workers, not the main thread. So a window close in the package
  tests reaches `-[NSAnimation _runBlocking]` on a worker. No probe shows how. The candidates are a close from a detached
  task or a dispatch block, a panel or popover close, or a close that waits on something only a worker can finish.
- The full package suite is off limits for this run, so the hang was not reproduced and the thread count was not taken
  again.
- The decision on where to turn animation off depends on that mechanism. A close off the main thread is a bug of its own.
  A switch in the fixtures would hide it. Name the mechanism first, for example with an in-process thread walk after a
  suspect test class, then size the fix.
