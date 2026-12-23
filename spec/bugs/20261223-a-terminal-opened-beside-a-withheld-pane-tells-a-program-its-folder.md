# A terminal opened beside a withheld pane tells a program that pane's folder

**Status:** open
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

## Fix

One design call: which part gives way. The options:

- Withhold `held-directory`, and the title, on a pane whose directory came from a pane the caller was not shown. The
  terminal still starts where the user would expect. The mark has to be saved with the layout, and it has to end at
  some point, such as when the shell reports another directory. The terminal's title and screen can still name the
  folder to a program with the capture or screen powers. A saved mark needs a payload version change under ADR-06, or a
  schema version change when it sits on the pane's wrapper.
- Read-scope the terminal's directory, as a viewer's file is scoped. Every terminal outside the scope loses its
  `held-directory` and title, the user's own terminals too. This changes what existing programs are told.
- Refuse the inherited start. A pane opened beside a withheld pane, with no directory named, starts in home. It closes
  the report, the title, and the screen at once. A program that relied on the inherited folder now starts elsewhere.
  A program's open would then start elsewhere than the user's same open. ADR-15, which is proposed, speaks to that: "An
  action means one thing, whoever starts it".
- Accept it. A program that controls a pane and may open terminals can run `pwd` in one. Record that
  `held-directory` is not a boundary for such a program, and say so in `docs/scripting.md`.
