# UTERM-018 M1-M2: open in the nearest capable pane

Started 2026-11-28, as the fifth row of a `/work-queue next 8` run. The run's state is in
[the UTERM-023 M1 report](20261128-uterm-023-m1-the-command-starts-clean.md). Every commit is in this repo, on
`agent/petunia`.

The row has no dependencies. Its base is "Move UTERM-054 M1-M4's finished row to history". M3-M5 are not in this
run.

## Best guesses from the plan

- M1 reuses `PaneTree.edgeDistances(from:)` for the metric. The tie rule is new: deeper shared split first, then the
  nearest child index, then reading order, then pane ID.
- The one shared entry point reports "origin not in tree" and leaves the fallback to each caller, since UTERM-061 and
  UTERM-064 want different fallbacks.
- M1 wires the scripts' nearest rule to the shared function. UTERM-064 M1 later moves that call into find-query
  ordering, when it removes `{:nearest}`.
- File checks use fixtures only, so Finder opens are not rewired before M3, which waits on UTERM-062.

## UTERM-018 M1

### What was built

- The pane model has one nearest rule, `PaneTree.nearestOrder(from:)` and `nearest(from:among:)`. It ranks by edge
  distance with groups transparent. Ties go to the deeper shared split, then the closer child index, then reading
  order, then pane ID. An origin outside the tree has no order, and each caller picks its own fallback.
- Scripts' `{:nearest}` calls it. With an origin outside the tree, it keeps the old reading-order fallback.
- Applet type declarations gain URL schemes with ranks, and the catalog audit checks them. The browser declares
  `http` and `https` at the owner rank.
- `RoutedOpener.route(_:from:caller:)` is the one entry point. It returns a pane, a new pane with its revalidated
  origin, a hand-off to macOS, a cancel, or a refusal.
  - The walk stays in the origin's window and skips controller-owned groups. A file is placed in a pane only when its
    applet replaces its source.
  - A saved per-type choice still wins. The origin is checked again after every wait.
  - A link with no capable pane asks once. `mailto:` opens without a question. A scheme no app handles is refused.
  - A program caller with no live anchor is refused, never given the user's focus (ADR-16 P3), and never handed off.
- No caller uses `route` yet. Finder and File > Open keep their placement until M3, which waits on UTERM-062.
- UTERM-004's nearest paragraph is marked "Superseded in part by UTERM-018".

### Implementer best guesses

- `SystemHandoff` duplicates the browser's `URLOpening` for now, since WindowKit cannot import BrowserApplet. M2
  removes `URLOpening` from the applets.
- The hand-off question reads "Open this link in <App>?", with the address cut at 200 characters.
- Two applets at one scheme rank: the first declared wins at run time, and the catalog audit is the guard.

### Review

- Reviewer: no correctness or security defects.
  - Fixed: the browser's scheme declaration had been deferred to M2 without plan approval. It is now declared, with a
    test that the shipped catalog passes the audit.
  - PLAUSIBLE, fixed: UTERM-004's entry was labelled a Correction of fact, but it records a behavior change. It is now
    "Superseded in part by UTERM-018".
  - PLAUSIBLE, fixed: a new-pane route carried no origin, so a caller could place it beside a stale pane. It now
    carries the revalidated origin.
  - Fixed: tests now cover a group between two splits, and a group member as both origin and candidate.
  - Fixed: the controller-owned-group filter is now shared as `userCandidates(appletTypeID:in:)`, so UTERM-061 can
    reuse it. Comment fixes.
- adr-impact: PLAUSIBLE ADR-16 P3 risk, fixed. The walk fell back to the user's focus for any caller. A program
  caller is now refused instead. Consistent with ADR-02, ADR-08, ADR-14, and ADR-17. No candidates.

### Checks

- `make fmt-check lint check`, `make build`, and UI `build-for-testing`: pass.
- Touched package classes: 142 tests before the review and 156 after it, all passing.
- `caffeinate -dimsu make test-package`: 3694 tests, 10 skipped, 0 failures, in 348 s.
- No UI test: no UI-visible behavior changed.
