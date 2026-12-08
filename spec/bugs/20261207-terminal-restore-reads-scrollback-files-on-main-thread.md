# A restored terminal reads and deletes its scrollback files on the main thread

**Status:** open
**Estimate:** medium; one non-trivial decision, where the read happens. The step could take the text, but a step must stay free of effects a discarded launch would regret, and `take` deletes the file.
**Found:** 2026-12-07, while building the off-main restore step for UTERM-051 M2

## Observed

`TerminalApplet.init(engine:restored:directories:scrollbackStore:)` reads and deletes the saved scrollback of each
tab inside the main-thread build. A shell tab calls `scrollbackStore?.take(id)` at
`Packages/UnitermKit/Sources/TerminalApplet/TerminalApplet.swift` near line 332. A program tab calls
`scrollbackStore?.remove(id)` near line 353.

`ScrollbackStore.take` in `ScrollbackStore.swift` reads the whole file with `Data(contentsOf:)`, decodes it, and then
removes the file. ADR-08 allows only local work whose duration uniterm bounds on the main thread. A scrollback file
has the size of the text the terminal held when the app quit, and the build reads one for every tab of every restored
terminal pane. The wait grows with the tab count and with each tab's scrollback.

## Cause

The restore step that UTERM-051 M2 moved off the main thread decodes the description only. It leaves the file reads in
the build on purpose. `take` deletes the file it reads. A step has no effect a discarded launch would regret, and a
quit during the read discards the step's value. A step that took the text would lose the file for a launch that never
used it.

## Repro

Plant a layout with a terminal pane of many shell tabs, each naming a large scrollback file in the terminal config
folder's `scrollback` folder. Launch. The restored terminal's build reads each file on the main thread. A sample of
the main thread during the launch shows `ScrollbackStore.take` under the build.

Not run. The read is by inspection of the code above.

## Fix

Not settled. Two options.

- The step reads each file and returns the text. A separate main-thread step deletes the file after the build. A quit
  during the read leaves every file in place, since nothing has deleted one. The value then holds the text of every tab.
- The build keeps a path and the pane reads the file when it starts, off the main thread. The pane shows the text a
  moment after the window.

Either option changes when a saved scrollback file is deleted.
