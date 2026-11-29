# UTERM-064 M1: programs name their targets

Started 2026-11-28, as the seventh row of a `/work-queue next 8` run. The run's state is in
[the UTERM-023 M1 report](20261128-uterm-023-m1-the-command-starts-clean.md). Every commit is in this repo, on
`agent/petunia`.

The row depends on UTERM-069, UTERM-018 M1, UTERM-054 M4, and UTERM-063 M2. This run finished the first three, and
UTERM-063 M2 was already DONE. Its base is "Mark UTERM-069 implemented and move its finished row to history".

## Best guesses from the plan

- Opaque identities are tagged strings, such as `t:<epoch>.<serial>`, which cannot be read as today's integers. External
  versions are at 0, so a later change lands in place.
- The find query is ordered by UTERM-018 M1's shared nearest function and limited to UTERM-054's tab scope. It replaces
  `{:nearest}`.
- The scripting conventions go in a new `docs/scripting.md`.
- Checks that need UTERM-054 M5's capture call or UTERM-062's viewer tabs are tested through the host API where the
  code exists. Otherwise they move by amendment to the milestone that builds what they need.

## UTERM-064 M1

### What was built

- A program names a place by an opaque identity it was given: a kind letter and 128 random bits, mapped by a table
  that lasts one launch. A program cannot build one or read a pane number from one. Closing a place forgets it.
- ScriptWire targets are an identity (tag 3), `:own-window` (tag 2, kept), or `:own-tab` (tag 4). Target forms 0 and
  1 and the old `list-panes` call are retired by name, so an old message is refused and never reinterpreted.
- A new find query on ScriptWire and on the exec wire returns identities. It is ordered by UTERM-018 M1's shared
  nearest function and limited to the caller's reach and UTERM-054's tab scope. It replaces `{:nearest}`.
- Every open, send, layout, and form answer carries identities. The pane listing says who owns each tab.
- The exec hello carries the driver's pane identity. A command with no pane identity, and a layout that does not place
  the driver's own pane, are refused by name. A command on the driver's own pane still works after Disconnect or
  Revoke. This closes the bug "exec driver cannot name its pane for a first layout".
- The browser schema's `tab` argument is gone, since no program can get that text now.
- ADR-02 gained the paragraph the user approved on 2026-11-27. `docs/scripting.md` holds the scripting conventions.
- UTERM-004 and UTERM-069 carry "Superseded in part by UTERM-064" markers. UTERM-054 M5 and UTERM-055 M1 carry the
  capture check moved out of M1. UTERM-018 M1's nearest check now names the find query.

### Implementer best guesses

- Identities are random, not a counter, so a program cannot guess the next one.
- Aliases are keywords `:own-<kind>`. UTERM-069's `{:own-window true}` struct is refused by name, and wire tag 2 is
  kept.
- The find query uses the caller's reach. The user's own opens keep their group filter. They answer different
  questions.
- An applet with no tab-scope rule gives the caller its tabs only on a pane in the caller's group. UTERM-062 replaces
  this.
- A tab outside the caller's scope answers as a place that is not open, the same as one that is gone.
- ADR-02 is not rewritten into principles with handles. The user approved only the added paragraph, and a rewrite of
  the accepted ADR's text needs the user's review.

### The user's decision on the find query

- "Finding an identity to name" is the user's decision of 2026-11-26. The decision names three owners and three
  orders, and its example's booleans `:mine true` and `:nearest true` could not say all of them.
- The run built the example as written, and recorded a pending override that recommended `:owner` and `:order`.
- On 2026-11-28 the user chose the override. The query takes `:applet`, `:owner` (`:me`, `:other`, or `:user`),
  `:title`, and `:order` (`:first`, `:last`, or `:nearest`). `:mine`, `:nearest`, and `:last` are refused by name with
  their replacement. The decision's example now reads `(first (find-tabs {:applet :browser :owner :me :order
  :nearest}))`.

### Review

- Reviewer: no identity leaks across callers, and no find reaches past the caller's scope.
  - Fixed: the first build refused the user's own example spelling. See the decision above.
  - Fixed: the frozen and open proposals that the change touches had no markers or moved checks.
  - Fixed: a `layout` frame that placed no pane of the driver's was not refused by name. Its test was written with the
    fix, since package tests could not run then. It pins the fix, not the bug.
  - Fixed: `:own-tab` had no test of its success path.
  - CONFIRMED, fixed: a new extension separated a struct from its doc comment.
  - Fixed: an empty find title was accepted by the decoders, a dead browser argument, the log entries' tags, a stale
    comment, and long lines.
- adr-impact: consistent with ADR-01, ADR-02, ADR-08, ADR-13, and ADR-14.
  - ADVISORY: ADR-16 is proposed. Its line "Listing places does not say who made them" is stale now that listings name
    the owner. The proposal's Impacts already flags it. ADR-16 is left for the user.
  - No ADR candidates pass the bar.

### Checks

- `make check`, `make build`, and UI `build-for-testing` pass. `make fmt-check` fails only on other sessions' files.
- `proposals.py check` reports only the row's finish.
- `caffeinate -dimsu make test-package`: 3831 tests, 10 skipped, 30 failures, all in `ScriptAskJanetTests`. Its fake
  host still answered `open-form` with a bare handle. The shipped helpers read the new reply. After the fix the class
  and three neighbors pass, 36 tests.
- UI, 12 classes: 67 tests, 3 failures. Two REPL tests typed the old forms, and a Questions fixture passed the whole
  new `open-form` reply to `wait-form`. After the fixes, a rerun of six classes passed 18 of 19. The last failure was a
  REPL assertion that still expected the old typed line. `ReplUITests` then passed on its own.
- After the user's find-query change: `caffeinate -dimsu make test-package` passes 3831 tests, 10 skipped, 0 failures.
  No UI test uses the find query.

### Left to the user

- A real exec driver's first layout names its own pane, and a script's find reads right in the REPL.

## Paused

The user asked to pause after this milestone. The row review, UTERM-064's finish, and UTERM-047 M1-M2 had not run.

## Row review

The row review ran in the next run, a `/work-queue next 6` started on 2026-11-28. Its state is in
[the UTERM-047 M1-M2 report](20261128-uterm-047-m1-m2-rate-limit-status-per-source.md). The range is the one commit
"Let programs name places by identities they were given". The fixes are in "Refuse a place a program cannot reach
before saying what kind it is".

- Reviewer: no CONFIRMED defect, and no regression of the milestone review's fixes.
  - Fixed: two As built bullets were false. The own-tab success path has a package test, and the UI classes ran.
  - Fixed: UTERM-061's M1 checks still named the scripts' `{:nearest}` rule, which this milestone retired. UTERM-061 is
    amended in place, as a run best guess. One amended check now says a nearest-ordered find with no source pane is
    refused by name, as `MainWindowController+Find.swift` does. If the scripts' clause in UTERM-061's first decision was
    the user's, it needs a Pending override instead. Its Decision Log says so.
  - Fixed: the As built's "the viewers' answers are UTERM-062's" narrowed M1's coverage with no record. A Decision Log
    entry now gives the reason. The user's decision text is unchanged.
  - Fixed: the user's 2026-11-28 edit to "Finding an identity to name" had no Amended marker. Its log entry now
    restates the old example.
  - Fixed: UTERM-069's supersession marker left a 160-column line. Rewrapped.
  - PLAUSIBLE, confirmed by trace and fixed: a program holding a window identity for another window got "names a
    window", and a tab identity it could not reach got "names a tab, and this call takes a pane". Both told it the
    place existed. The settled rule gives one answer for "not open" and "not yours". The regression test
    `testAnotherWindowsIdentityAnswersAsAPlaceThatIsNotOpen` failed on the unfixed code with that `badArgument`, and
    passes after. The tab-branch reorder has no test of its own, since it needs a fixture with partial authority.
  - PLAUSIBLE, confirmed: "a real exec driver's first layout names its own pane" was not left to the user.
    `ExecLayoutTests.testADriverHasOneLayoutInPreparationAtATime` runs the real `driver.pl`, which reads its pane
    identity from the hello and lays out `@own`.
  - PLAUSIBLE, confirmed: a REPL find was reachable by a UI test.
    `ReplUITests/testAFindQueryTypedInTheReplAnswersAndARetiredKeyIsRefusedByName` now covers it.
- adr-impact: no conflicts. The ADR-02 paragraph matches the text the user approved on 2026-11-27. The scheme's
  "opaque, never built from parts" property is stated in no ADR. The user declined an ADR for it on 2026-11-27, so it
  is not raised again.

### Checks

- `make fmt-select` on the changed Swift files, `make check`, `make build`, and UI `build-for-testing` pass.
- `caffeinate -dimsu make test-package-select PACKAGE_TESTS=WindowScriptingTests` passes. The class took about 10
  seconds with its build. The new test took 0.09 seconds.
- `caffeinate -dimsu make test-app-select` on the new REPL test passes, in 6.5 seconds.
- `proposals.py check` reports only UTERM-064's finish.

### Left to the user

- Nothing. Both checks the milestone left to the user are covered by tests now.
