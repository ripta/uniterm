# UTERM-050 M1-M3: the current directory never blocks the main thread

This is the first row of the `/work-queue next 2` run that started on 2026-12-07. It carries the run state. The second
row's report is `20261207-uterm-048-m2-m5-pane-inspector.md`.

## Run state

- Base commit: "8< --- snip ---", on top of "Say a file of empty objects has rows and no columns".
- The run is serial, in the main checkout. No row branches or worktrees.
- Specs live in the code repo, so each milestone commit carries its proposal edits and this report.

| Milestone | Run status |
| --- | --- |
| UTERM-050 M1 | DONE |
| UTERM-050 M2 | DONE |
| UTERM-050 M3 | DONE |
| UTERM-048 M2 | DONE |
| UTERM-048 M3 | DONE |
| UTERM-048 M4 | DONE |
| UTERM-048 M5 | DONE |

No row is held or blocked. UTERM-048 M2-M5 waits in-run on this row, since its M2 needs UTERM-050 M1's fix.

Planning notes:

- `make ci-waiting-evidence` reported the UTERM-060 M5 and M7 checks as WAITING. Neither row is in this run. The
  first-try count reads 22 of 50, so that check is still WAITING. GitHub would not serve 23 app jobs' logs. They bear
  only on UTERM-060, so the run left them unread.
- The user decided one question at planning. `AppletUndoState` will require `Encodable`, so the Pane Inspector can show
  the undo part raw. That decision belongs to UTERM-048 M2.

## M1: The property does no file-system work

Commits: "Return current directories as held, and list them as held-directory". A separate commit, "Match
the capitalized kind word in the external-sheet badge test", fixes a UI test another session's commit had left stale.

### What was built

- Each of the five `currentDirectory` implementations now does one string test, `AppletDirectory.absolute`, and no
  file-system work. The viewers return their file's folder, or else their start directory, both as held. The step
  from a gone folder to the start directory is gone.
- The contract's doc states the rule. It says the path may be gone, unreachable, or from another machine whose shell
  reported `localhost`.
- `CurrentDirectoryContractTests` holds a table keyed by type ID, with a guard against `BuiltInApplets.declarations`.
  It covers an image viewer showing a folder.
- `list-panes` reports `held-directory` and retires `directory`. The Janet docstring and `docs/scripting.md` say what
  the field may hold. ScriptWire and `uniterm/api-version` stay at 0.
- A terminal tab opened with no directory named checks on the main thread. It tries the reported directory, then its
  own start directory, then home, until M2. Script `open-tab` no longer hands the terminal the property's value.

### Checks

| Check | Result |
| --- | --- |
| `make fmt-check`, `make lint`, `make check` | pass |
| `make test-package-select` over the planned classes | pass, 193 s |
| full `make test-package` | pass, 821 s |
| `make test-app-select UI_TESTS='OpenPanelUITests PendingRequestsUITests ReplUITests ScriptRunUITests'` | 25 pass, 1 fail, 243 s; the failure is below |
| `make test-app-select UI_TESTS='PendingRequestsUITests'` after the test fix | pass, 62 s |
| fix round: `make fmt-check`, `make lint`, `AppletCatalogTests TerminalAppletTests` | pass |
| `proposals.py check` | clean |

Scope: as planned. The planned list already took the full package suite for the wire change, so a reach verdict
could add nothing. The coordinator therefore skipped the design-critic reach check. UI scope follows the project's
"Test Scope" rule.

The UI failure was `PendingRequestsUITests.testTheExternalSheetsAndBadgeForReview`. The commit "Title controller menu
items by name, with the rest on a second line" capitalizes the first word of a controller's menu detail, so the kind
word reads "External". That commit updated MarkerUITests and missed this test. The coordinator confirmed the cause by
trace. The fix lands as its own commit, and the class passes.

### Best guesses

- The new key is `held-directory`. The docs held no earlier name, and the other multi-word keys use hyphens. It is
  logged in the proposal.
- The fallback for a tab with no directory moved into the terminal's `openTab`. Script `open-tab` passes nil when the
  call names no directory. The fallback now tries the tab's start directory before home, as M1's text says.
- The terminal fake for the catalog test lives in `AppletCatalogTests`, and was not moved into `AppletTestSupport`.
  Moving it would make the support target depend on the terminal modules. `TerminalSurface` and `Theme` joined the
  test target's dependencies.

### Review

- Reviewer: no blocking findings.
  - The image-viewer folder case was missing from the catalog table. Fixed.
  - The `openTab` doc named a check the reader could not see. The doc now says where it happens. Fixed.
  - "A script-named `open-tab` directory reaches libghostty unchecked" was PLAUSIBLE. It is not confirmed:
    `checkDirectory` checks it off the main actor first.
  - "The retired-key test is weak" was dismissed. M1's bullet requires that test.
- adr-impact: consistent with ADR-08 and ADR-13. ADR-13's version-0 carve-out covers the key rename. It found no
  conflict and no ADR candidate that passes the bar.
  - ADVISORY: the terminal's main-thread fallback check stays until M2, as planned.
  - ADVISORY: script `send` hands viewers an unchecked start directory. M2's open-panel resolve covers the place
    viewers use it.

### Freeze hunks from another session

`proposals.py freeze` reports hunks in UTERM-003, UTERM-017, and UTERM-042, all with origin `other`. This run did not
make them, and left them alone. They are listed for the user.

## M2: One resolver checks a directory off the main thread before use

Commit: "Check every start directory off the main thread through one resolver".

### What was built

- A new leaf module, `DirectoryResolution`, holds:
  - `DirectoryResolver`
  - `ResolvedDirectory`, whose only initializer is fileprivate
  - `DirectoryHint`, `StartDirectory`, and `PanelStart`
- How the resolver works:
  - Checks run on a private concurrent dispatch queue, with one check in flight per path.
  - At most 8 distinct paths are checked at once. Beyond that, checks wait in FIFO order for a free slot.
  - It tries the reported directory, then the starting one, then home.
  - It replaces both old `@concurrent exists` helpers.
  - `AppDelegate` builds the one instance and injects it.
- A raw string cannot reach the session start.
  - `TerminalLaunch.workingDirectory` is a non-optional `ResolvedDirectory`.
  - `scripts/check-resolved-directory.sh` runs in `make check` and `make build`, and has a self-test. It scans whole
    files, so a conformance or initializer split across lines, or placed in an extension, also fails it.
- Terminal tabs wait on their folder. A waiting tab shows `TerminalWaitingView`.
  - The view names the folder, cleaned, and has a "Start in Home Folder" button.
  - It drops typed keys, and stays out of the key-view loop.
  - A late start is found again by tab ID and generation. It takes the keyboard only when the host asked for it and
    the waiting view still held it.
- Reopen is split into begin, reopen, and end calls. An entry waiting on its check leaves the reopen list. It stays in
  the saved layout, and the depth trim skips it. A failure puts it back.
- Script `open-tab` and layouts check before they act. The open panel and the map's Save As wait at most 2 seconds on
  an injected clock, then open in home and post a status message.
- The REPL takes home from the resolver.
- A debug-only `UNITERM_TEST_STALLED_DIRECTORY` hook stalls chosen paths for UI tests. `DirectoryWaitUITests` covers
  the waiting view, "Start in Home Folder", and the panel's fallback to home.

### Checks

| Check | Result |
| --- | --- |
| `make fmt-check`, `make lint`, `make check` | pass |
| full `make test-package` | 5792 tests, 0 failures, 851 s |
| full `make test-app` | 389 tests, 0 failures, 2958 s |
| `make build` | pass, 25 s |
| fix round: `make fmt-check lint check`, check-script self-test | pass |
| fix round: `ReopenClosedTests TerminalReopenTests UndoCloseTests` | pass, 11 s |
| fix round: `make test-app-select UI_TESTS='TabsUITests PaneTreeUITests'` | pass, 118 s |
| `proposals.py check` | clean |

The coordinator confirmed the exit codes of these runs in cg's run history. Scope: as planned, with the full package
and UI suites. The reach check was skipped, because the planned scope was already the full suite.

The first full runs found 6 package failures and 1 UI failure. All came from this change, and all were fixed before
the passing runs above.

The UI failure was `WindowsUITests.testPopOutPaneKeepsARenderedMarkdownPageItsScrollAndItsKeyboard`. AppKit chose the
waiting view as a restored window's first responder. The text viewer then read the view's later hide as the user
moving away. Two changes fix it:

- The waiting view no longer becomes a key view.
- A late start takes the keyboard only when the host asked for it.

A regression test failed before that fix and passes after it.

### Best guesses

- The plan's approved guesses were kept:
  - the module name
  - the cap of 8, with FIFO beyond it
  - the 500 ms grace before the reopen message
  - the waiting view's accessibility IDs
  - a non-optional `TerminalLaunch.workingDirectory`
  - the begin, reopen, and end contract
  - one resolver per app
- A layout now checks its named directories before it builds applets. So a layout with a bad shape that also names a
  dead mount reports the shape error only after the mount answers.
- M2's bullet "A tab or pane a script opened never takes focus" was amended. It was an autonomous review line, not a
  user decision.
  - A script's tab takes the keyboard only when its pane held it.
  - A pane a script opens is focused by the window, as it was before.
  - The pane half reverses the original wording. The user should see it, so the final report raises it.
- When a script's `open-tab` names no directory, it resolves the applet's hint first. A tab that cannot start is refused
  with "the tab did not open", and leaves no tab.
- `AppletSourceFactory` still takes a string. That string is a file's folder, not a current directory.
- Script `send`: the viewers only store and report the start directory it hands them. Every place that uses it as a
  location now goes through the resolver.

### Review

- Reviewer: no blocking issues.
  - CONFIRMED, fixed: when the reopen walk ended mid-check, it dropped the failures it had already collected. A
    regression test failed before the fix.
  - PLAUSIBLE, confirmed, fixed: the check script missed multi-line and extension conformances and initializers.
  - Informational: the layout order, and the focus-bullet amendment. The amendment's bookkeeping is correct.
- adr-impact: consistent with ADR-03, ADR-04, ADR-05, ADR-07, and ADR-08. It found no conflict.
  - ADVISORY: a parked `stat` outlives a closed pane. The cap of 8 bounds it, and it holds no applet resources.
  - ADR candidate: "a folder a program reported never starts a shell in home without the user's press". It fails the
    bar, because it binds one applet's behavior. It was not recorded.

## M3: libghostty no longer touches the start directory on the main thread

Commit: "Stop libghostty opening the start directory on the main thread".

### What was built

- Patch `006-start-directory-off-main-thread.patch` joins the five earlier patches against the v1.4.0 pin.
  - Surface creation no longer opens or stats the start directory. It only expands a leading `~/`.
  - A new `fallback_directory` surface field carries uniterm's home. It sits behind a `_`-prefixed config field, so no
    user key reaches it.
  - When the IO thread's access check fails, the shell starts in that home, with `PWD` set to match.
  - When the child's `chdir` fails, it tries that home and then `/`. Both environments are built before the fork.
  - The home never enters the child's environment, and never changes `HOME`.
  - When there is no fallback, the patch drops the stale `PWD` that upstream left behind.
- `TerminalLaunch.fallbackDirectory` is a required `ResolvedDirectory`. The terminal and the REPL pass the resolver's
  home, and the check script guards the field.
- `FileCallProbe` is a test-only C target. It rebinds the file-call stubs of the bundle that holds libghostty.
  `SurfaceCreationFileCallTests` shows that surface creation makes no call on the start directory on the main thread.
  Positive controls show that the probe records main-thread calls and the IO thread's `faccessat`.

### Checks

| Check | Result |
| --- | --- |
| `make ghostty`, `GHOSTTY_OFFLINE=1 make ghostty`, `make ghostty-offline-check` | pass. All six patches apply with no fuzz |
| `make fmt-check`, `make lint`, `make check`, check-script self-test | pass |
| full package suite through `run-swift-tests.sh 120 swift test` plus `LogStoreTests` | 5802 tests, 0 failures, 842 s |
| `make test-app-select` over 8 terminal-related classes | 76 tests, 0 failures, 407 s |
| full `make test-app` | 389 tests, 0 failures, 2921 s |
| `make build` | pass |
| fix round: `make ghostty`, `make ghostty-offline-check`, fmt, lint, check | pass |
| fix round: probe, launch, shell-word, and frame-capture tests, plus `TerminalSessionIntegrationTests` through `swift test` | 66 tests, 0 failures |

Red-first results:

- The search-only directory test failed on the 001-005 artifact. The shell started in the app's directory, because
  the main-thread open failed.
- A plumbing-only 006 kept the old open and fallback. Against it, the three fallback tests failed, and the probe saw a
  main-thread `openat` on the start directory.

The full package suite ran through `swift test`, not `make test-package-select`. Under `make`,
`TerminalSessionIntegrationTests.testShellSeesTheScrubbedEnvironmentAndUnitermsIdentity` ends the test process. That
is the filed bug `20261205-environment-test-crashes-ghostty-under-make.md`. The implementer reproduced it on the
base commit, from a `git archive` extract. M1 and M2's full `make test-package` runs passed, so the abort shows up
only under the select target.

Tooling note: SwiftPM does not relink the test bundle when only `libghostty-internal.a` changes. Touch a
`TerminalSurface` source to force the relink.

### Best guesses

- When the passed home cannot be entered, the child starts in `/` with `PWD=/`, so the result does not depend on
  where the app was launched.
- The home travels as an explicit launch field, not inside `ResolvedDirectory`.
- The IO thread does not check the fallback itself, since a second check could block on a dead home.
- A fallback equal to the start directory is not retried, so a failed `chdir` goes straight to `/`.

### Review

- Reviewer: no correctness or security failures. Fixed:
  - The probe published its event slots without ordering. Each slot now has a release and acquire ready flag.
  - The probe now watches more calls, including `chdir`, `fchdir`, and `readlink`. A main-thread self-test covers them.
  - The probe now restores `__DATA_CONST` to read-only after each write.
  - The patch's comments are rewrapped to about 100 columns.
  - The Decision Log now records the rule against retrying a fallback equal to the start directory.
- adr-impact: consistent with ADR-01, ADR-04, ADR-07, and ADR-08, with no conflict.
  - ADVISORY, hidden state: after an IO-thread or child fallback, a tab saves and reports the folder it asked for
    until the shell sends OSC 7. libghostty does not report the folder the child entered. As built records this, and
    the final report raises it with the user, per the project's rule on hidden state flow.
  - A weak ADR candidate, the patch policy for the pinned libghostty, was not recorded. Doc drift was noted:
    UTERM-001 says "No patch mechanism exists until the first patch does", which is stale.

## Row review

Commit: "Mark UTERM-050's interim M1 notes as superseded by M2".

- Reviewer: no correctness or security findings.
  - M1's As built was stale against the final code. Three bullets are now marked superseded by M2, and M2's As built
    says the interim main-thread check is gone. Fixed.
  - The patch-count trail was thin. The M3 Decision Log entry now says why the text moved from "three" and "fourth" to
    five and 006. Fixed.
  - A grep of the tree found no remaining main-thread check of a current directory, and no raw string reaching
    libghostty.
- adr-impact over the row: consistent with ADR-01, ADR-02, ADR-03, ADR-05, ADR-07, ADR-08, ADR-11, ADR-13, and ADR-14.
  It found no conflict.
  - ADVISORY, against ADR-16, which is still proposed: a script's `open-tab` held on a dead mount has no handle and no
    bound. `open-pane` and `open-window` answer with an ID at once. Revisit if ADR-16 is accepted.
- The fixes changed only the proposal text, so no tests ran.

## Final review

Commit: "Correct two notes in the UTERM-050 and UTERM-048 proposals".

The final review covered the whole run.

- Reviewer: no correctness, security, or plan defects across both rows. It checked how the two rows meet:
  - The inspector's directory reads go through `currentDirectory` and stored terminal fields, with no file-system work.
  - Both proposals agree with each other, and the bug files and indexes are closed consistently.
  - No scratch or debug artifacts are left outside `#if DEBUG`.
- Two corrections of fact, each with its Decision Log entry:
  - UTERM-050's M1 As built had its "Superseded by M2" text spliced mid-sentence. It was reordered.
  - UTERM-048's ADR candidate overstated the gate. A correction entry gives the narrower reading: pick mode only.
- adr-impact over the whole run: no conflicts, and the range edits no ADR.
  - ADVISORY, ADR-17, which is proposed: the inspector, the status bar, and the wire word the directory differently.
  - Uncovered decisions, deduplicated across both rows:
    - An accessor or observer reports held state and does no I/O.
    - A resolved type gates a launch at compile time.
    - Pick mode's app-wide input gate. This one is recorded as Undecided in UTERM-048.
    - The `Encodable` undo requirement, a weaker candidate.
- `proposals.py check` leaves one finding, the UTERM-048 Pending override, which awaits the user.

The run is done. No row is held or blocked, and nothing was stashed.
