# A window's script tab numbers keep an entry for every tab ever seen

**Status:** fixed 2026-12-09. The pane-level half was fixed 2026-11-24, and the tab-level half by
[UTERM-058](../proposals/UTERM-058-palette-tab-work-on-the-main-thread.md) M2.
**Fixed:** 2026-12-09
**Estimate:** small for each half; no open design decisions. See "Triage notes".

## Observed

A script lists the tabs of a pane that opens and closes tabs all day, such as a controller-driven browser pane. Each
tab the script sees gets a number. The window keeps that number, in both directions, after the tab closes. The two maps
grow with every tab a script has ever seen in the window, for the window's lifetime.

## Cause

- `ScriptTabNumbers` (`Packages/UnitermKit/Sources/WindowKit/WindowIDSource.swift`, about lines 69-87) adds a pair to
  `numbers` and `tabs` the first time a script sees a tab. Nothing removes a pair.
- Its doc comment says a number "that names a closed tab names nothing, never another tab". That holds because numbers
  only grow. It does not need the closed tab's pair to stay.

## Repro

Confirmed on 2026-11-24 with a throwaway package test, through `list-panes` in a real window with fake applets:

1. List a pane's tabs, then close one tab in that pane. The closed tab's number still resolves to its tab ID.
2. List the tabs of a second pane, then close that pane. All three of its numbers still resolve to their tab IDs.

## Fix

Drop a tab's pair when the tab closes or its pane leaves the window. `last` keeps growing, so a number is still never
reused, and a closed tab's number still resolves to nothing.

### Pane-level half, fixed 2026-11-24

`ScriptTabNumbers` now records the pane each number was issued in. Both pane close paths drop that pane's entries, next
to the window's other per-pane records. A controller that opens, lists, and closes panes no longer grows the window's
numbers. Scripts see no change: a stale reference still gets "the tab is not open in that pane".

Files changed:

- `Packages/UnitermKit/Sources/WindowKit/WindowIDSource.swift`: the pane record and `forget(pane:)`
- `Packages/UnitermKit/Sources/WindowKit/WindowScripting.swift`: each number is issued with its pane
- `Packages/UnitermKit/Sources/WindowKit/MainWindowController.swift`: `describeAndClose` and `discard` forget the pane
- `Packages/UnitermKit/Tests/WindowKitTests/WindowScriptingTests.swift`: the regression test
  `testClosingAPaneDropsItsTabNumbers`, which failed before the fix
- `Packages/UnitermKit/Tests/WindowKitTests/WindowIDSourceTests.swift`:
  `testForgettingAPaneDropsOnlyItsEntriesAndReusesNoNumber`

The launcher swap needs no drop. The launcher has no applet type declaration, so its pane is never remote-controlled. A
script can never see its tab, so the tab never gets a number.

### Tab-level half, fixed 2026-12-09

By then `PlaceIdentities` had replaced `ScriptTabNumbers`. It draws an opaque identity at random for each place, so the
"numbers" above are identities. The fix is the same: drop a tab's entry when the tab closes.

The window now hears each closed tab by ID in the applet's tab report, and drops its identity by key. A whole-list
report drops the identities of tabs the pane no longer lists, through a per-pane index, so no other pane is asked. An
identity is never reissued, since each is a fresh draw checked against the table. A closed tab's identity resolves to
nothing, and the table holds no entry for it in either direction.

Files changed:

- `Packages/UnitermKit/Sources/WindowKit/PlaceIdentities.swift`: the per-pane index, `forget(tabs:in:of:)`,
  `forgetTabs(in:of:keeping:)`, and `tabIdentityCount(in:of:)`
- `Packages/UnitermKit/Sources/WindowKit/MainWindowController.swift`: the report handler drops identities
- `Packages/UnitermKit/Tests/WindowKitTests/WindowScriptingTests.swift`:
  `testClosingATabDropsItsIdentityWhileThePaneStaysOpen` and `testClosingManyTabsInOneReportDropsEveryIdentity`
- `Packages/UnitermKit/Tests/WindowKitTests/PlaceIdentitiesTests.swift`: the keyed drop, the pane prune, and the index

## Triage notes

Triaged on 2026-11-24. The design calls were:

- The close signal comes from UTERM-058 M2's remove report. It is the tab store's journal, which the applet drains.
  Diffing a pane's tabs at every report would add the per-report main-thread walk that UTERM-058 removes. A separate
  close callback would give one fact two vocabularies, which UTERM-058 rejected.
- Dropping a pair changes nothing a script sees. `locate` in `WindowScripting.swift` gives the same error for a number
  never issued and for a closed tab. The dispatcher's authority check re-resolves the tab before a command runs.
  Reopened tabs get new IDs in both the terminal and the browser, so a dropped number never needs to come back.
- No full-list report drops a numbered tab today. One-tab applets set a new tab ID only in their initializers. UTERM-058
  M2 reports the questions applet's placeholder swap by ID.
