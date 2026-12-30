# A terminal opened beside a withheld pane tells a program that pane's folder

**Status:** fixed 2026-12-29
**Fixed:** 2026-12-29
**Estimate:** small; no open design decisions. The user chose to read-scope every pane's folder and titles, terminals
included.
**Observed:** 2026-12-23

## Observed

A program may control a pane whose folder its read scope does not hold. `list-panes` then withholds that pane's title
and `held-directory`. The program can still learn the folder. It opens a terminal beside the pane and names no
directory. The terminal starts in the pane's folder, and `list-panes` reports the terminal's `held-directory` with no
scope check.

The same reach exists through a viewer pane that shows a file outside the scope. The terminal then starts in the file's
folder. The file's name stays withheld.

## Cause

Two parts meet.

- A pane opened with no directory takes the directory of the pane it opens beside, whatever the caller may be told of
  that pane. `openPane` and `openInWindow` in `Packages/UnitermKit/Sources/WindowKit/WindowScripting.swift` do this
  through `controller.directory(of:)`, and so does `openFirst` there. A layout request takes its anchor's directory the
  same way, in `stageLayout` in `Packages/UnitermKit/Sources/WindowKit/MainWindowController.swift`.
- `ListPanesProjection.shown` in `Packages/UnitermKit/Sources/WindowKit/ListPanesProjection.swift` judges a pane only
  through `UserFileSourcing`. `TerminalApplet` does not adopt it, so a terminal's directory is always reported.

## Repro

Confirmed with a window test on 2026-12-23, with a real File Explorer applet and a stand-in for the terminal. A program
with a read scope of one folder opened an explorer pane, with remote control, on that folder's parent. `list-panes`
listed the pane with an empty title and no `held-directory`. The program then opened a terminal beside it with no
directory. `list-panes` listed the new pane with the parent folder under `held-directory`. Expected: the folder stays
withheld.

The stand-in reported the directory the window passed to it. `TerminalApplet` reports the directory it was asked for
while it waits, and the shell's directory once started.

The viewer path is traced, not run. `TextViewerApplet.currentDirectory` is the shown file's folder, and the open reads
it through the same call. The layout and first-pane paths are traced too.

The repro names the folder in the first open. A program learns something new when the pane is one it did not open, such
as a pane of a group it adopted.

## Checked on 2026-12-28

Run as temporary window tests in the VM, since removed. Each used a stand-in for the terminal.

- A program opened an explorer pane inside its scope. The test then moved the pane to a folder outside the scope, with
  a new selected tab, as a user would. The explorer pane listed no title and no directory. A terminal opened beside it
  listed the outside folder under `held-directory`. So the program need not have named the folder itself. The same
  happens with no read scope at all.
- An external program opened a terminal with `:own-window` and no directory. The terminal listed the directory of the
  user's focused pane, which the program cannot address or list. It did so for a caller with no window yet, and for one
  whose window was known. The paths are `openFirst`, which anchors on the focused pane, and `externalAnchor`, which
  can anchor on the window's largest pane.

## Is it a bug?

For:

- `UserFileSourcing` says a caller outside the scope "is told nothing that comes from the file: not its name, its
  folder, or what is in it" (`Packages/UnitermKit/Sources/AppletKit/AppletCommandHandling.swift` lines 84 to 88).
- An external program learns the folder of a pane it was never given. ADR-14 P1 and P2 keep the user's panes out of
  reach without a grant. They speak of control, not of reading a directory.

Against:

- A terminal's directory is never read-scoped, by `ListPanesProjection.shown`. `docs/scripting.md` line 141 reports
  `held-directory` with no scope exception.
- Starting where the neighbour is, is documented at `docs/scripting.md` line 152.
- The written promises name the file's own pane: `docs/scripting.md` line 1101 and UTERM-087 M2. M2 also asks that a
  terminal beside an explorer start in its folder.
- Only a folder path gets out. No file name and no listing do.

## Fix

The design calls are open. ADR-15, which is accepted, says "An action means one thing, whoever starts it" (P1). The
project instructions also ask that implicit inheritance be raised with the user as an explicit decision.

- Withhold `held-directory`, and the title, on a pane whose directory came from a pane the caller was not shown. The
  terminal still starts where the user would expect. The mark has to be saved with the layout, and it has to end at
  some point, such as when the shell reports another directory. The terminal's title and screen can still name the
  folder to a program with the capture or screen powers. A saved mark needs a payload version change under ADR-06, or a
  schema version change when it sits on the pane's wrapper.
- Read-scope the terminal's directory, as a viewer's file is scoped. Every terminal a program can list, outside its
  scope, loses its `held-directory` and title. That includes the terminal the program runs in.
- Refuse the inherited start. A pane a program opens beside a pane it is not told about, with no directory named, starts
  in home. A program's open would then start elsewhere than the user's same open. A program that relied on the
  inherited folder starts elsewhere.
- Refuse it only for an anchor the program cannot address, which closes the external case and leaves the rest.
- Accept it, and say in `docs/scripting.md` that `held-directory` is not a boundary. A program cannot type into a
  terminal pane, since `TerminalApplet` takes no commands, so it could not learn the folder by running `pwd` there.

## Fix, 2026-12-29

A program is now told a pane's folder, its title, and its tabs' titles only when its read scope holds the folder the
pane reports. The rule is the one a viewer's file already followed, applied to every pane.

- `ListPanesProjection.shown` in `Packages/UnitermKit/Sources/WindowKit/ListPanesProjection.swift` judges a pane that
  shows no file by its `currentDirectory`, and each tab by the new `Applet.currentDirectory(of:)`. `list-panes`,
  `find-panes`, `find-tabs`, and the members of an adopted group all go through it.
- `TerminalApplet` answers each tab's own directory. Other applets answer the pane's.
- A pane that reports no directory keeps its titles. The terminal still starts where its neighbour is, so a
  program's open and the user's still start in the same place.
- `docs/scripting.md` says so under `list-panes` and under the viewer rules.

What this changes for scripts: a program with no read scope is told no terminal's `held-directory` or titles. That
includes the REPL, which holds no read scope. No UI test or example read either.

Not covered, as before: a program that holds the capture or screen power can read a folder off a terminal's screen.

Tests: `testListPanesHidesTheFolderAndTitlesOfAPaneOutsideTheScope` in `PathReadWindowTests` failed before the change,
with the title and the folder told, and passes. Two older tests listed a folder with no read scope, and now hold one.

Checked in the test VM: the full package suite, 9,324 tests with 50 skipped, failed only in the two older tests that
were then given a read scope, and those classes pass. `ReplUITests`, `ExecPaneUITests`, and `ControllerConsentUITests`
passed, 40 tests. A folder whose path holds a control character is never inside a read scope, so it is never told.
