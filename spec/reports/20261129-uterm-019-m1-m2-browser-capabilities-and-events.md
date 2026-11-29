# UTERM-019 M1-M2: browser capabilities, permissions, and page events

Started 2026-11-29, as the third row of a `/work-queue next 6` run. The run's state is in
[the UTERM-047 M1-M2 report](20261128-uterm-047-m1-m2-rate-limit-status-per-source.md). Every commit is in this repo,
on `agent/petunia`.

The row's base is "Move UTERM-070 M1-M4's finished row to history, and queue M5 for the user's check". It has no
dependencies.

## Best guesses from the plan

- M1 adds the pane capture power to the descriptor, since it runs before UTERM-054 M5. Both proposals say whichever
  ships first adds it.

## Run conditions

- From UTERM-070 M4 on, UI test runs could not start: "Authentication canceled. System authentication is running."
  UI classes run once a run can start.

## UTERM-019 M1

### What was built

- A browser `capabilities` command, needing no power and no arguments, answers from the set the applet computed at
  startup and never waits on WebKit. It lists only capabilities this build implements, which is none yet. Each later
  milestone adds its names.
- A command whose capability is off gets `unsupported-capability`, checked after the permission check so a caller
  without the power learns nothing about the build.
- Four new permission kinds join the descriptor by name alone: browser script, browser input, browser cookies, and
  pane capture. A permission that names a version refuses the whole descriptor.
- A built-in `uniterm/browser` Janet module with a `capabilities` helper. It reads an older build's `:bad-argument` as
  an empty set. It resolves in a script, a controller package, and a declared file, and a packaged file cannot shadow
  it. The lint counts its calls as sent commands.

### The user's decision on review text

- The "Permissions" decision is the user's: "Each build's review text describes only what that build grants." The
  first build named page events, page settings, PDF output, find, and the new kinds' commands, none of which exist yet.
  The review fixed that.
- Browser read and browser navigation keep edition 0 and their earlier text. M2 moves browser read to edition 1 when
  it adds page events. M4 moves browser navigation to edition 1 when it adds page settings.
- Browser script, input, cookies, and pane capture say this build grants nothing for them yet. Each moves to edition 1
  with its full text in the milestone that first grants it: M3, M6, M5, and UTERM-054 M5. Pane capture moves again, to
  edition 2, at M4 for PDF output and find. Each move asks the user again.
- A Pending override beside the decision recommends the other reading: a kind means what its edition says, and the
  sheet names what the approval covers from now on. That reading would avoid the re-asks at M2 to M6. It needs the
  user's answer.

### Best guesses

- The capabilities command names the pane, not a tab, so a script can ask before it opens a tab. Amended.
- The capability check runs after the permission check. Tagged as an addition.
- A permission held at an edition other than the build's holds no command power. Tagged as an addition.

### Review

- Reviewer: the descriptor reading, the editions, the check order, and the Janet module's sandbox ordering and roots
  were confirmed clean.
  - Fixed, the user's decision: see above. The checks in M1 to M6 and UTERM-054 M5 that said otherwise are amended.
  - Fixed: the capabilities reply listed 11 capabilities, though only the command itself existed. A script that
    trusted it would be refused. It lists only implemented ones now.
  - CONFIRMED, fixed: the lint ignored `(import uniterm/browser)`, so a file calling `capabilities` was told it never
    used its pane control. `testTheBrowserModulesHelperCountsAsASentCommand` failed 7 of 9 cases first.
  - Found and fixed in the review round: the controller package loader did not resolve `uniterm/browser`, so the
    import failed in a package and a declared file. `testTheBrowserModuleResolvesFromAControllerPackage` and
    `testAPackagedBrowserFileCannotShadowTheBuiltInModule` failed first.
  - Fixed: a doc comment's width and its stale "schema 1.0", and a Decision Log citation of the superseded ADR-09.
- adr-impact: consistent with ADR-08, ADR-11, ADR-13, ADR-14, and ADR-18. No ADR candidates.

### Checks

- `make fmt-check`, `make check`, `make build`, `make fuzz`, and UI `build-for-testing` pass. Every external version is
  still 0.
- `caffeinate -dimsu make test-package`: 4021 tests, 3 failures, all in the known
  `ProcessReaperTests.testTheReaperLogsThePidPathAndFailuresButNotAGoneHelper` log-read flake. The run before it had
  none.
- `proposals.py check` reports the four earlier Pending overrides and the new one here.
- `ControllerConsentUITests`, `BrowserRemoteUITests`, and `MarkerUITests` could not run: "Authentication canceled.
  System authentication is running." The consent sheet's new wording has not been seen on screen.
- `make fuzz` took about 30 minutes, against about 5 on 2026-11-27. The slowest test, JSON chunking, went from 28 to
  935 seconds with the same seed and unchanged scanner code. Load from other sessions on the machine is the suspect.

### Left to the user

- The Pending override on the review-text decision.
- The consent sheet's wording for the new kinds, once UI runs can start.

## UTERM-019 M2

Not started.
